#!/bin/sh
# Скрипт запуску аддона FPL Bot.
#
# Що робить:
#   1. Читає налаштування з вкладки «Конфігурація».
#   2. Перший раз створює SSH-ключ і показує його в журналі
#      (його треба додати в GitHub як Deploy key — лише читання, без «Allow write access»).
#   3. Забирає код бота з приватного репозиторію (або оновлює його).
#   4. Запускає слухача: python3 bot.py --listen. Упав — перезапускає.
#      Якщо вписано токен GitHub — слухач ще й будить GitHub Actions (пости, табло)
#      і передає ідеї адмінів у журнал (workflow «Ідея» в репо бота).
#      Якщо вписано ID чату ліги — ще й пише онлайн-голи в групу.
#
# Усе, що має пережити перезапуск, лежить у /data (ключ, код, offset).

SSH_DIR=/data/ssh
KEY="$SSH_DIR/id_ed25519"
REPO_DIR=/data/repo

# Повідомлення в «Журнал» аддона
log_info() { echo "[INFO] $*"; }
log_warn() { echo "[УВАГА] $*"; }
fail() { echo "[ПОМИЛКА] $*"; exit 1; }

# --- 1. Налаштування ---------------------------------------------------------
# Home Assistant кладе вкладку «Конфігурація» у файл /data/options.json
OPTIONS=/data/options.json
option() {
    python3 -c 'import json,sys; v=json.load(open(sys.argv[1])).get(sys.argv[2]); print("" if v is None else v)' "$OPTIONS" "$1"
}
TELEGRAM_BOT_TOKEN="$(option telegram_bot_token)"
FPL_LEAGUE_ID="$(option fpl_league_id)"
# Хто адмін: числові Telegram ID (надійно); нікнейми — лише поки ID не вписані
ADMIN_IDS="$(option admin_ids)"
ADMIN_USERNAMES="$(option admin_usernames)"
GIT_REPO="$(option git_repo)"
GIT_BRANCH="$(option git_branch)"
# Необов'язково: токен для будильника GitHub Actions (порожньо — будильник вимкнений)
GH_DISPATCH_TOKEN="$(option github_token)"
# Необов'язково: ID групи ліги — для онлайн-голів (порожньо — вимкнені)
TELEGRAM_CHAT_ID="$(option telegram_chat_id)"

if [ -z "$TELEGRAM_BOT_TOKEN" ]; then
    fail "Не вписано telegram_bot_token. Відкрий вкладку «Конфігурація» аддона, впиши токен від @BotFather і запусти аддон знову."
fi

# --- 2. SSH-ключ для GitHub --------------------------------------------------
mkdir -p "$SSH_DIR"
chmod 700 "$SSH_DIR"
if [ ! -f "$KEY" ]; then
    log_info "Створюю SSH-ключ для GitHub (лише перший раз)…"
    ssh-keygen -q -t ed25519 -f "$KEY" -N "" -C "home-assistant-fpl-bot" \
        || fail "Не вдалося створити SSH-ключ."
fi
# Ключ лише для того, щоб забирати код. Сам аддон у GitHub нічого не пише:
# ідеї адмінів записує workflow «Ідея» (його запускає слухач токеном будильника).
export GIT_SSH_COMMAND="ssh -i $KEY -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$SSH_DIR/known_hosts -o ConnectTimeout=20"

show_key() {
    log_warn "=================================================================="
    log_warn "GitHub ще не пускає аддон у репозиторій бота."
    log_warn "Додай цей ключ: GitHub → репозиторій Fpl-league-bot → Settings →"
    log_warn "Deploy keys → Add deploy key. Title: Home Assistant,"
    log_warn "Key: рядок нижче. Галочку «Allow write access» НЕ став — ключу досить читати."
    log_warn "Ключ — рядок між лініями нижче (від ssh-ed25519 до кінця):"
    echo "------------------------------------------------------------------"
    # Сам ключ — окремим рядком без позначок, щоб скопіювати без зайвого
    cat "$KEY.pub"
    echo "------------------------------------------------------------------"
    log_warn "Перезапускати нічого не треба: я перевіряю кожні 30 секунд."
    log_warn "=================================================================="
}

# Чекаємо GitHub, лише якщо коду ще нема (перший запуск): без нього нічого запускати.
# Якщо код уже є — не чекаємо: після перезавантаження інтернет чи GitHub можуть
# бути недоступні, а бот має запуститись і з тим кодом, що є (див. крок 3).
if [ ! -d "$REPO_DIR/.git" ]; then
    attempt=0
    until git ls-remote "$GIT_REPO" >/dev/null 2>&1; do
        # Нагадуємо ключ одразу і далі раз на ~5 хвилин, щоб не засмічувати журнал
        if [ $((attempt % 10)) -eq 0 ]; then
            show_key
        fi
        attempt=$((attempt + 1))
        sleep 30
    done
    log_info "GitHub пускає ✅"
fi

# --- 3. Код бота -------------------------------------------------------------
if [ ! -d "$REPO_DIR/.git" ]; then
    log_info "Завантажую код бота (гілка $GIT_BRANCH)…"
    rm -rf "$REPO_DIR"
    if ! git clone -q -b "$GIT_BRANCH" "$GIT_REPO" "$REPO_DIR"; then
        fail "Не вдалося завантажити код. Перевір git_repo і git_branch у «Конфігурації»."
    fi
else
    log_info "Оновлюю код бота (гілка $GIT_BRANCH)…"
    # Якщо минулого разу git застряг посеред rebase (конфлікт в ideas.md) — скасовуємо
    git -C "$REPO_DIR" rebase --abort >/dev/null 2>&1
    if git -C "$REPO_DIR" fetch -q origin; then
        git -C "$REPO_DIR" checkout -q "$GIT_BRANCH" 2>/dev/null \
            || git -C "$REPO_DIR" checkout -q -B "$GIT_BRANCH" "origin/$GIT_BRANCH"
        if ! git -C "$REPO_DIR" pull -q --rebase origin "$GIT_BRANCH"; then
            # Не вийшло акуратно — беремо код точно як на GitHub.
            # Ідеї, які ще не встигли запушити, зберігаємо копією в /data.
            git -C "$REPO_DIR" rebase --abort >/dev/null 2>&1
            cp "$REPO_DIR/data/ideas.md" /data/ideas_backup.md 2>/dev/null
            git -C "$REPO_DIR" reset -q --hard "origin/$GIT_BRANCH"
            log_warn "git pull не вдався — взяв код точно з GitHub. Копія ідей: /data/ideas_backup.md"
        fi
    else
        log_warn "Не вдалося з'єднатися з GitHub — запускаю код, що вже є (оновлю при наступному старті)."
        log_warn "Якщо це повторюється при живому інтернеті — перевір Deploy key у GitHub (ключ: $(cat "$KEY.pub"))."
    fi
fi
log_info "Версія коду: $(git -C "$REPO_DIR" log -1 --format='%h %s')"
# Публічна половина ключа — не секрет. Показуємо щоразу: знадобиться, щоб
# перевірити або заново додати Deploy key у GitHub (лише читання).
log_info "Ключ аддона (Deploy key у GitHub, лише читання): $(cat "$KEY.pub")"
if [ -z "$GH_DISPATCH_TOKEN" ]; then
    log_warn "Нема «Токена GitHub для будильника»: будильник і журнал ідей вимкнені."
fi

# --- 4. Запуск слухача -------------------------------------------------------
export TELEGRAM_BOT_TOKEN FPL_LEAGUE_ID ADMIN_IDS ADMIN_USERNAMES GH_DISPATCH_TOKEN TELEGRAM_CHAT_ID
cd "$REPO_DIR" || fail "Немає папки з кодом"
while true; do
    python3 -u bot.py --listen
    log_warn "Бот зупинився (код $?). Перезапуск через 30 секунд…"
    sleep 30
done
