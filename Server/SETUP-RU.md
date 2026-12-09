# Настройка Cloudflare для Wet Sign — пошагово

Всё укладывается в бесплатные лимиты. Шаги, которые делаю я (агент) после вашего входа,
помечены 🤖. Ваши шаги — 👤.

## 1. Аккаунт 👤

1. Откройте https://dash.cloudflare.com/sign-up
2. Зарегистрируйтесь (email + пароль), подтвердите почту.
3. Войдите в дашборд.

## 2. Домен 👤 (рекомендуется, но можно пропустить)

Без домена Worker будет жить на `https://wet-sign-share.<ваш-сабдомен>.workers.dev` —
это рабочий вариант с валидным HTTPS, можно стартовать так и добавить домен позже.

Если домен есть или купили (дешёвый `.xyz` ~$1/год, или через Cloudflare Registrar):

1. Дашборд → **Websites** → **Add a domain** (или «Add a site»).
2. Введите домен (например `example.com`) → Continue.
3. Выберите план **Free** → Continue.
4. Cloudflare просканирует DNS-записи → Continue.
5. Появятся два nameserver'а, например `ada.ns.cloudflare.com` и `bob.ns.cloudflare.com`.
6. У регистратора домена замените NS-серверы на эти два.
7. Ждите активации (обычно минуты–часы, придёт письмо). Статус: Websites → домен → Active.

## 3. R2 (хранилище IPA) 👤

1. Дашборд → левое меню → **R2 Object Storage**.
2. Нажмите **Get started** / выберите план.
3. ⚠️ Потребуется привязать карту или PayPal. В рамках free-лимитов списаний не будет:
   - 10 ГБ хранения в месяц;
   - 1 млн операций записи + 10 млн чтений в месяц;
   - **трафик наружу бесплатный** (раздача IPA ничего не стоит).
4. После активации бакет создам я: `wrangler r2 bucket create wet-sign-ipas` 🤖
   (или вручную: R2 → **Create bucket** → имя `wet-sign-ipas` → Create).

## 4. Вход для деплоя 👤

На этом Mac в терминале:

```sh
cd Server
npx wrangler login
```

Откроется браузер → нажмите **Allow**. Всё. Дальше деплой делаю я 🤖:

```sh
npx wrangler r2 bucket create wet-sign-ipas
openssl rand -hex 32                     # генерирую UPLOAD_TOKEN
npx wrangler secret put UPLOAD_TOKEN     # сохраняю токен в Worker
npx wrangler deploy                      # деплой
```

При первом деплое wrangler спросит сабдомен для `workers.dev` — выберете любой
(например `wet-sign`). Я подскажу в моменте.

## 5. Свой домен для Worker 🤖/👤 (если домен подключён)

После деплоя:

1. Дашборд → **Workers & Pages** → **wet-sign-share** → **Settings** → **Domains & Routes**.
2. **Add** → **Custom Domain** → введите `share.example.com` → Add.
3. Cloudflare сам создаст DNS-запись и сертификат (минута–две).

Или я пропишу `[[routes]]` в `wrangler.toml` и задеплою сам 🤖.

Итоговый URL сервера: `https://share.example.com` (или workers.dev-адрес).

## 6. Access — «только свои» 👤 (опционально, рекомендуется)

Пускает на страницы установки только людей из вашего списка почт (до 50 бесплатно).

1. Дашборд → **Zero Trust** (при первом входе: придумайте имя команды, план Free).
2. **Access** → **Applications** → **Add an application** → **Self-hosted**.
3. Заполните:
   - Application name: `Wet Sign install pages`;
   - Session duration: `24 hours`;
   - Application domain: субдомен `share`, домен `example.com`, **path: `i/*`**.
4. **Next** → политика:
   - Policy name: `Allowed readers`;
   - Action: **Allow**;
   - Include → Selector: **Emails** → впишите почты получателей.
5. **Save**.

⚠️ Важно: защищайте **только путь `i/*`**. Пути `/m/*`, `/f/*`, `/api/apps`, `/genPlist`
защищать нельзя — их запрашивают установщик iOS и приложение без браузера, они не смогут
пройти email-подтверждение. Эти пути и так закрыты неугадываемыми ID.

Как это работает: получатель открывает ссылку `/i/<id>` → видит экран Cloudflare →
вводит свою почту → получает одноразовый код → вводит код → попадает на страницу установки.

## 7. Именованный туннель 👤 (опционально, альтернатива R2)

Нужен, если хотите шарить с Mac без хранения IPA в R2, но со стабильным адресом.
Если настроен сервер (шаги 3–5), туннель не обязателен.

1. **Zero Trust** → **Networks** → **Tunnels** → **Create a tunnel** → **Cloudflared**.
2. Имя: `wet-sign` → **Save tunnel**.
3. Скопируйте **tunnel token** (длинная строка).
4. Вкладка **Public Hostname** → **Add a public hostname**:
   - Subdomain: `tunnel` (НЕ `share`, если там уже Worker!), домен: `example.com`;
   - Service: Type **HTTP**, URL **`localhost:8765`**.
5. В macOS-приложении: **Settings → Cloudflare tunnel** → hostname `tunnel.example.com` + токен.

## 8. Настройка приложений 👤

Возьмите у меня URL сервера и UPLOAD_TOKEN (или готовую b64-строку профиля).

**macOS**: Settings → **Install link server**:
- URL: `https://share.example.com`
- Upload token: `<токен>`

**iOS**: Settings → **Link server**: те же URL и токен → **Save Server Settings**.

Или проще: Settings → **Configuration profile** → вставьте b64-строку → **Apply Config**.

**Раздача другим пользователям:**
1. На своём устройстве: Settings → Configuration profile → **Copy Reader Config**.
2. Отправьте строку получателю (мессенджер/почта).
3. Получатель: Settings → Configuration profile → вставить → **Apply Config**.
4. У него вкладка Apps работает (просмотр/установка), загрузки нет — токена у него нет.

## Что в итоге где живёт

| Что | Адрес | Кто имеет доступ |
| --- | --- | --- |
| Страница установки | `https://share.example.com/i/<id>` | все со ссылкой (+ Access, если включён) |
| Манифест / IPA | `/m/<id>`, `/f/<id>` | установщик iOS, неугадываемый ID |
| Список Apps | `/api/apps` | все, у кого настроен сервер |
| Загрузка / удаление | `/api/links…` | только владелец с UPLOAD_TOKEN |
| Генерация манифеста для iOS | `/genPlist` | приложение Wet Sign |

## Минимум, чтобы всё заработало

1. Аккаунт (шаг 1).
2. R2 с картой (шаг 3).
3. `npx wrangler login` (шаг 4).
4. Сказать мне — я задеплою, проверю и дам URL + токен + b64-профили.

Домен, Access и туннель — по желанию, можно добавить позже.
