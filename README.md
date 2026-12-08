# Playground

## Аддони для Home Assistant

Цей репозиторій — ще й репозиторій доповнень Home Assistant.

| Аддон | Що робить |
|---|---|
| [FPL Bot](fpl_bot/) | Telegram-бот FPL-ліги: цілодобово відповідає адмінам в особистих |

**Як додати:** Home Assistant → Налаштування → Доповнення → Магазин доповнень →
⋮ (вгорі праворуч) → Репозиторії → вставити адресу:

```
https://github.com/emmlive88/Playground
```

## 📱 Табло ліги FPL (Telegram Mini App)

Workflow `.github/workflows/fpl-board.yml` кожні 30 хв бере код бота з приватного
репо Fpl-league-bot, збирає свіжі дані з FPL і викладає табло на
https://emmlive88.github.io/Playground/ — цю адресу і дано боту в @BotFather.
Як налаштувати — див. README бота, розділ «Mini App».
