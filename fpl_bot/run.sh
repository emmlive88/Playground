#!/usr/bin/with-contenv bashio
# Скрипт запуску аддона FPL Bot.
#
# Що робить:
#   1. Читає налаштування з вкладки «Конфігурація».
#   2. Перший раз створює SSH-ключ і показує його в журналі
#      (його треба додати в GitHub як Deploy key з правом запису).
#   3. Забирає код бота з приватного репозиторію (або оновлює його).
#   4. Запускає слухача: python3 bot.py --listen. Упав — перезапускає.
#      Якщо вписано токен GitHub — слухач ще й будить GitHub Actions (пости, табло).
#      Якщо вписано ID чату ліги — ще й пише онлайн-голи в групу.
#
# Усе, що має пережити перезапуск, лежить у /data (ключ, код, offset).

SSH_DIR=/data/ssh
KEY="$SSH_DIR/id_ed25519"
REPO_DIR=/data/repo

# --- 1. Налаштування ---------------------------------------------------------
TELEGRAM_BOT_TOKEN="$(bashio::config 'telegram_bot_token')"
FPL_LEAGUE_ID="$(bashio::config 'fpl_league_id')"
ADMIN_USERNAMES="$(bashio::config 'admin_usernames')"
GIT_REPO="$(bashio::config 'git_repo')"
GIT_BRANCH="$(bashio::config 'git_branch')"
# Необов'язково: токен для будильника GitHub Actions (порожньо — будильник вимкнений)
GH_DISPATCH_TOKEN=""
if bashio::config.has_value 'github_token'; then
    GH_DISPATCH_TOKEN="$(bashio::config 'github_token')"
fi

# Необов'язково: ID групи ліги — для онлайн-голів (порожньо — вимкнені)
TELEGRAM_CHAT_ID=""
if bashio::config.has_value 'telegram_chat_id'; then
    TELEGRAM_CHAT_ID="$(bashio::config 'telegram_chat_id')"
fi

if [ -z "$TELEGRAM_BOT_TOKEN" ] || [ "$TELEGRAM_BOT_TOKEN" = "null" ]; then
    bashio::exit.nok "Не вписано telegram_bot_token. Відкрий вкладку «Конфігурація» аддона, впиши токен від @BotFather і запусти аддон знову."
fi

# --- 2. SSH-ключ для GitHub --------------------------------------------------
mkdir -p "$SSH_DIR"
chmod 700 "$SSH_DIR"
if [ ! -f "$KEY" ]; then
    bashio::log.info "Створюю SSH-ключ для GitHub (лише перший раз)…"
    ssh-keygen -q -t ed25519 -f "$KEY" -N "" -C "home-assistant-fpl-bot" \
        || bashio::exit.nok "Не вдалося створити SSH-ключ."
fi
# Цей ключ використовує і git тут, і бот, коли пушить ідеї
export GIT_SSH_COMMAND="ssh -i $KEY -o IdentitiesOnly=yes -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$SSH_DIR/known_hosts"

show_key() {
    bashio::log.warning "=================================================================="
    bashio::log.warning "GitHub ще не пускає аддон у репозиторій бота."
    bashio::log.warning "Додай цей ключ: GitHub → репозиторій Fpl-league-bot → Settings →"
    bashio::log.warning "Deploy keys → Add deploy key. Title: Home Assistant,"
    bashio::log.warning "Key: рядок нижче, і ОБОВ'ЯЗКОВО галочка «Allow write access»."
    bashio::log.warning ""
    bashio::log.warning "$(cat "$KEY.pub")"
    bashio::log.warning ""
    bashio::log.warning "Перезапускати нічого не треба: я перевіряю кожні 30 секунд."
    bashio::log.warning "=================================================================="
}

attempt=0
until git ls-remote "$GIT_REPO" >/dev/null 2>&1; do
    # Нагадуємо ключ одразу і далі раз на ~5 хвилин, щоб не засмічувати журнал
    if [ $((attempt % 10)) -eq 0 ]; then
        show_key
    fi
    attempt=$((attempt + 1))
    sleep 30
done
bashio::log.info "GitHub пускає ✅"

# --- 3. Код бота -------------------------------------------------------------
if [ ! -d "$REPO_DIR/.git" ]; then
    bashio::log.info "Завантажую код бота (гілка $GIT_BRANCH)…"
    rm -rf "$REPO_DIR"
    if ! git clone -q -b "$GIT_BRANCH" "$GIT_REPO" "$REPO_DIR"; then
        bashio::exit.nok "Не вдалося завантажити код. Перевір git_repo і git_branch у «Конфігурації»."
    fi
else
    bashio::log.info "Оновлюю код бота (гілка $GIT_BRANCH)…"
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
            bashio::log.warning "git pull не вдався — взяв код точно з GitHub. Копія ідей: /data/ideas_backup.md"
        fi
    else
        bashio::log.warning "Не вдалося з'єднатися з GitHub — запускаю те, що є."
    fi
fi
# Від чийого імені бот комітить ідеї
git -C "$REPO_DIR" config user.name "Home Assistant"
git -C "$REPO_DIR" config user.email "ha@fpl-league-bot.local"
bashio::log.info "Версія коду: $(git -C "$REPO_DIR" log -1 --format='%h %s')"

# --- 4. Запуск слухача -------------------------------------------------------
export TELEGRAM_BOT_TOKEN FPL_LEAGUE_ID ADMIN_USERNAMES GH_DISPATCH_TOKEN TELEGRAM_CHAT_ID
cd "$REPO_DIR" || bashio::exit.nok "Немає папки з кодом"
while true; do
    python3 -u bot.py --listen
    bashio::log.warning "Бот зупинився (код $?). Перезапуск через 30 секунд…"
    sleep 30
done
