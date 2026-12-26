# Commy

**Открытый прокси-клиент для ваших серверов.**

[Скачать для Android](https://github.com/Makhkets/commy/releases) · [План развития](docs/07-roadmap.md) · [Изменения](CHANGELOG.md) · [English](README.md)

[![CI](https://github.com/Makhkets/commy/actions/workflows/ci.yml/badge.svg)](https://github.com/Makhkets/commy/actions/workflows/ci.yml) [![Core](https://github.com/Makhkets/commy/actions/workflows/core.yml/badge.svg)](https://github.com/Makhkets/commy/actions/workflows/core.yml) [![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](https://github.com/Makhkets/commy/blob/main/LICENSE) [![Status](https://img.shields.io/badge/status-alpha-orange.svg)](https://github.com/Makhkets/commy/blob/main/docs/07-roadmap.md) [![sing-box](https://img.shields.io/badge/sing--box-v1.13.21-2FD98A.svg)](https://github.com/SagerNet/sing-box) [![Flutter](https://img.shields.io/badge/Flutter-3.44.8-0468D7.svg)](https://flutter.dev)

<div align="center">

<table>
<tr>
<td align="center" width="33%">
<img src="docs/screenshots/home-connected-slate.png" width="250" alt="Сланцевая тема по умолчанию">
</td>
<td align="center" width="33%">
<img src="docs/screenshots/home-connected-dark.png" width="250" alt="Чёрная тема">
</td>
<td align="center" width="33%">
<img src="docs/screenshots/home-connected-light.png" width="250" alt="Светлая тема">
</td>
</tr>
<tr>
<td align="center"><sub><b>Сланец.</b> Основная тема: единая палитра фона, кнопки и подписки.</sub></td>
<td align="center"><sub><b>Чёрная.</b> Та же компоновка на чёрном фоне.</sub></td>
<td align="center"><sub><b>Светлая.</b> Светлые поверхности и контрастные подписи.</sub></td>
</tr>
<tr>
<td align="center" width="33%">
<img src="docs/screenshots/diagnosis-dark.png" width="250" alt="Диагностика подключения: слои проверки — остановки той же линии, крестик там, где оборвалось">
</td>
<td align="center" width="33%">
<img src="docs/screenshots/routing-light.png" width="250" alt="Маршрутизация: режим сегментами, правила сгруппированным списком">
</td>
<td align="center" width="33%">
<img src="docs/screenshots/settings-dark.png" width="250" alt="Настройки сгруппированными списками">
</td>
</tr>
<tr>
<td align="center"><sub><b>Диагностика.</b> Та же линия через имя, порт, TLS и запрос — крестик на слое, который не прошёл.</sub></td>
<td align="center"><sub><b>Маршрутизация.</b> Глобально, по правилам или напрямую; правила по важности.</sub></td>
<td align="center"><sub><b>Настройки.</b> Видно, куда и когда Commy отправляет запросы.</sub></td>
</tr>
</table>

<sub>Собрано из тех же виджетов, что и приложение (<code>apps/commy/test/screenshots/capture_screenshots.dart</code>); телефон вокруг нарисован. Интерфейс на русском и английском. Дизайн — по принципам Apple: <a href="docs/04-design-system.md">docs/04-design-system.md</a>.</sub>

</div>

---

## Первое подключение

1. Установите [альфа-версию для Android](https://github.com/Makhkets/commy/releases).
2. Нажмите **+** и добавьте подписку, вставьте ссылку на сервер, отсканируйте QR-код или откройте файл.
3. Выберите сервер или **Авто**, нажмите кнопку подключения и разрешите создание VPN в Android.
4. Проверьте результат под именем сервера. После запуска туннеля Commy отдельно проверяет, доступен ли через него тестовый адрес.

Приложение подключается к серверам, к которым у вас есть доступ. При первом запуске
список пуст. Проект не предоставляет серверы и не продаёт доступ. Регистрация не требуется.

## Статус

Сейчас доступна **альфа-версия для Android**. Скриншоты и список функций относятся
к ветке `main`. Состав опубликованных сборок указан в [истории изменений](CHANGELOG.md).

| Платформа | Доступность |
|---|---|
| Android 7.0 и новее | APK для ARM64 и ARMv7 в [GitHub Releases](https://github.com/Makhkets/commy/releases). В сборке для разработки есть и x86-64 для эмуляторов. |
| iOS | [Этап M4](docs/07-roadmap.md). Ещё предстоит собрать нативный туннель и проверить его на устройстве. |
| Windows | В плане на 1.1 |
| macOS и Linux | В плане на 1.2 |

С `v0.1.0-alpha.9` релизы подписываются ключом проекта. Для проверки выполните
`apksigner verify --print-certs commy-<версия>.apk` и сравните SHA-256 сертификата
с `49f1018be3c298a94cdba9a4a92737300680562b7be095ddd4fe3e2e42d3882e`.

## Что умеет Commy

- **Помогает выбрать сервер.** Ищите по всем подпискам, отмечайте избранное,
  сортируйте по задержке или имени. В карточке подписки видны квота,
  срок действия и последнее обновление.
- **Управляет маршрутизацией.** Можно направить трафик через прокси,
  напрямую или по правилам. Доступны настройки DNS, выбор приложений
  и наборы правил.
- **Даёт доступ устройствам в доверенной сети.** Выберите порт HTTP и
  SOCKS5 и подтвердите раздачу. Прокси станет доступен **без пароля**.
  Доступ сохранится при смене сети. Выключить его можно на главной.
- **Показывает, что происходит с трафиком.** Откройте активные соединения,
  завершите отдельную передачу, найдите нужную строку в конфигурации со
  скрытыми секретами или сохраните отфильтрованный журнал в файл.
  Статистика показывает текущий сеанс и расход за семь дней.
- **Помогает переехать на другой телефон.** Сохраните резервную копию
  под паролем. Перед заменой данных Commy покажет состав копии.

## Приватность и ограничения

- В разделе **Настройки → Тишина в сети** перечислены
  дополнительные сетевые функции и их адреса. У проверки доступа в разделе
  **Пинг** и у проверки своего IP разные адреса. Свой IP можно проверить
  только вручную.
- Сканер QR на Android работает без сети. В текущей версии исходного кода
  отключены компоненты DataTransport, которые планировали отправку метрик
  ML Kit. После обновления на устройстве могут остаться записи из старой
  очереди. См. [проверку сканера](docs/09-security-privacy.md#qr-сканер-android).
- Вместе с запросом подписки приложение может отправлять `x-hwid`, случайный
  идентификатор установки. Его требуют некоторые панели. В разделе
  **Настройки → Идентификатор устройства** можно отключить отправку или
  сбросить значение.
- Данные доступа к серверам и ссылки подписок хранятся в защищённом
  хранилище. Файл SQLite с метаданными не зашифрован. Подробнее в
  [ADR-0007](docs/adr/0007-database-encryption.md).
- Если в Android включена блокировка соединений без VPN, замок на главной
  означает, что Commy держит блокирующий интерфейс. После аварийной остановки
  процесса до возврата службы DNS-запросы могут идти через обычную сеть.
  Откройте Commy снова и проверьте состояние. См. [результаты испытаний](docs/09-security-privacy.md)
  и [ADR-0016](docs/adr/0016-blocking-tun-under-lockdown.md).

## Протоколы

VLESS (включая Reality) · VMess · Trojan · Shadowsocks · Hysteria2 · TUIC ·
WireGuard · ShadowTLS · SOCKS · HTTP

Транспорты для VLESS, VMess и Trojan: TCP · WebSocket · gRPC · HTTP/2 ·
HTTPUpgrade · QUIC · **XHTTP** (`packet-up`, `stream-up`, `stream-one`; поверх
HTTP/1.1, HTTP/2 и HTTP/3, с Reality). В самом sing-box XHTTP нет — клиент наш,
лежит в [`core/xhttp`](core/xhttp), и сборка добавляет его в закреплённое ядро
без форка ([как и почему](docs/adr/0010-xhttp-transport.md)).

Импорт по ссылке-подписке, из share-ссылки, QR-кода, файла, диплинка или буфера обмена.
Ответы подписок читаются как обычный список, base64, Clash YAML или sing-box JSON, а
заголовки `subscription-userinfo` превращаются в отображаемые на карточке квоту и срок действия.

Интерфейс написан на [Flutter](https://flutter.dev), сетевое ядро основано на
[sing-box](https://github.com/SagerNet/sing-box). Есть русский и английский
языки, сланцевая, чёрная и светлая темы, а также системный режим.

## Документация

|                                                                               |                                          |
| ------------------------------------------------------------------------------ | ------------------------------------------ |
| [Видение](https://github.com/Makhkets/commy/blob/main/docs/00-vision.md)                          | Продукт, аудитория, явные не-цели          |
| [Стек](https://github.com/Makhkets/commy/blob/main/docs/01-stack.md)                              | Все зависимости и почему они выбраны       |
| [Архитектура](https://github.com/Makhkets/commy/blob/main/docs/02-architecture.md)                | Слои, поток данных, `CoreClient`           |
| [Платформенные туннели](https://github.com/Makhkets/commy/blob/main/docs/03-platform-tunnel.md)   | Как туннель работает на каждой ОС          |
| [Roadmap](https://github.com/Makhkets/commy/blob/main/docs/07-roadmap.md)                         | Этапы с критериями приёмки                 |
| [Безопасность и приватность](https://github.com/Makhkets/commy/blob/main/docs/09-security-privacy.md) | Модель угроз, чек-лист утечек          |
| [Решения (ADR)](https://github.com/Makhkets/commy/blob/main/docs/adr)                             | Architecture Decision Records              |

Документы спецификаций написаны на русском языке; код, идентификаторы и сообщения коммитов — на английском.

## Сборка

**Требования**

|                | |
| -------------- | ------------------------------------------------------- |
| Flutter        | 3.44.8 (поставляется с Dart 3.12.2)                      |
| Go | 1.26.8, как в [core/go.mod](core/go.mod) |
| JDK | 17 (используется в CI) |
| Android SDK    | platform 36, build-tools 36.0.0                          |
| Android NDK    | **28.0.13004108** — версия, с которой собирается sing-box |

**Сборка**

```
# Flutter и Dart версии из .fvmrc
fvm install

# 1. ядро sing-box -> apps/commy/android/app/libs/libbox.aar
#    gomobile пересобирает всё ядро заново под каждый ABI, поэтому начните с одного
COMMY_ANDROID_ABIS=android/arm64 scripts/build_core.sh android

# 2. Dart-часть. melos должен быть в PATH, а не просто в dev_dependency: его
#    скрипты вызывают `melos exec`, и `dart run melos run <script>` не может
#    разрешить это изнутри себя самого. Активируйте версию, закреплённую в pubspec.yaml.
fvm dart pub get
fvm dart pub global activate melos 6.3.3   # затем добавьте ~/.pub-cache/bin в PATH
melos bootstrap
melos run gen --no-select              # генерация кода drift + slang

# 3. запуск
cd apps/commy && fvm flutter run -d <device>
```

`--no-select` нужен только в неинтерактивном терминале: любой `melos run`, чей
скрипт использует фильтры по пакетам, иначе останавливается с запросом выбора.
На Windows запускайте melos из PowerShell, а не из Git Bash — там он падает при
декодировании вывода дочернего процесса в не-UTF-8 локали.

APK не соберётся без шага 1: ядро — это нативная библиотека, а не pub-пакет.
`scripts/build_core.sh` сам устанавливает `gomobile` и завершится с понятным
сообщением об ошибке, если отсутствует NDK.

**Если сборка ядра падает**, сначала посмотрите
[docs/13-libbox-reference.md](https://github.com/Makhkets/commy/blob/main/docs/13-libbox-reference.md).
Там разобраны четыре частые причины
ошибок — в том числе то, что `golang.org/x/mobile` из апстрима — это *не тот*
gomobile (sing-box нужен форк от SagerNet), и что `go mod tidy` молча
игнорирует `-tags`, из-за чего получается `go.sum`, который ломается позже,
уже на этапе компиляции.

**Проверки**

```
melos run analyze --no-select          # статический анализ; предупреждения = ошибки
melos run test --no-select             # unit- и widget-тесты
melos run test:golden --no-select      # проверка интерфейса в Linux
python3 scripts/check_wire_contract.py # контракт канала Dart и Kotlin
python3 scripts/test_emulator_stand.py # локальный тестовый сервер
```

Для проверки без подписки используйте [изолированный стенд](docs/18-emulator-testing.md).
Если эмулятор работает на x86-64, соберите ядро с `COMMY_ANDROID_ABIS=android/amd64`.

## Контрибьютинг

Контрибьюции приветствуются — см. [CONTRIBUTING.md](https://github.com/Makhkets/commy/blob/main/CONTRIBUTING.md).
CLA нет: контрибьюции принимаются на условиях GPL-3.0-or-later — той же лицензии,
что и у проекта, а значит его нельзя будет тихо перелицензировать или закрыть.

Нашли уязвимость безопасности? Пожалуйста, сначала прочитайте
[SECURITY.md](https://github.com/Makhkets/commy/blob/main/SECURITY.md) — не создавайте публичный issue.

## Лицензия

[GPL-3.0-or-later](https://github.com/Makhkets/commy/blob/main/LICENSE). Унаследована от sing-box,
и хорошо подходит: клиент, через который проходит весь ваш трафик, должен оставаться
открытым, в том числе и в форках.

Сторонние компоненты и совместимость лицензий: [docs/11-licensing.md](https://github.com/Makhkets/commy/blob/main/docs/11-licensing.md).

## Благодарности

[sing-box](https://github.com/SagerNet/sing-box) от SagerNet, без которого этот проект был бы
многолетним трудом, а не клиентом. [Hiddify](https://github.com/hiddify/hiddify-app) и [Karing](https://github.com/KaringX/karing)
доказали жизнеспособность связки Flutter + sing-box на всех пяти платформах.
