# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Ідентичність WebSocket-зʼєднання. До цього файлу її не було взагалі, і саме
# тому штатний примітив відкликання був НЕРОБОЧИЙ, а не «невживаний»:
# `subscribe_to_internal_channel` вимагає `connection_identifier.present?`
# (actioncable `connection/internal_channel.rb`), а без жодного `identified_by`
# набір `identifiers` порожній → ідентифікатор = `""` → канал відкликання не
# підписується, і `remote_connections…disconnect` летить у порожнечу.
#
# 🔒 ЩО ЦЕЙ ФАЙЛ НЕ РОБИТЬ — і це не недоробка, а вимір (`00_07` SEC.25, канон
# `04_04 §8.1`). Він встановлює ОСОБУ, а не право слухати конкретний стрім.
# Авторизацію підписки тут свідомо НЕ будували, бо обидві її половини впали:
#
#   (а) Клас каналу вибирає КЛІЄНТ. `connection/subscriptions.rb` бере
#       `id_options[:channel].safe_constantize` з клієнтського JSON і перевіряє
#       лише спадкування від `ActionCable::Channel::Base`. Підпис Turbo накриває
#       САМЕ ІМʼЯ стріму, не імʼя каналу (`streams_helper.rb`: `channel` —
#       звичайний атрибут, `signed-stream-name` — підписаний). А
#       `<turbo-cable-stream-source>` тримає `channel` в `observedAttributes`,
#       тож зміна атрибута перепідписує елемент САМА. Отже власний канал із
#       авторизацією обходиться одним рядком у devtools — і слухають його лише
#       ті, хто й так грав чесно.
#   (б) `reject` вбиває підписку ТИХО й НЕЗВОРОТНО. `reject()` кличе
#       `forget(subscription)`, підписка зникає зі списку, і `reload()` на
#       реконекті її вже не перевідправить; колбека `rejected` елемент не
#       визначає взагалі. Тобто fail-closed reject недосяжний для зловмисника
#       (він на іншому каналі) і калічить лише легітимного глядача, чиє імʼя
#       резолвер не впізнав. Той самий режим відмови, за який відкинуто TTL.
#
# Тому клас «підписане імʼя = безстроковий capability-токен» закрито НЕ тут, а
# окремою формою: `organizations.stream_epoch` у самому імені стріму [SEC.25 Ф3,
# `Organization#rotate_stream_epoch!`] — «покинути адресу» замість «гейтити
# підписника». Не дописуй сюди `subscribed`-гард, не звірившись із `04_04 §8.1`.
# ⚠️ Межа епохи, щоб не прочитати її ширше, ніж вона є: ротація — подія рівня
# організації (людину перенесли · імʼя злили), і ПЕРЕМИКАННЯ КОНТЕКСТУ адміном її НЕ
# тригерить (інакше один адмін перезавантажував би всю організацію). Тобто
# збережений токен переживає switch і далі — свідомий компроміс, не залишковий баг.
#
# ⚠️ Bearer-шляху тут НЕМАЄ свідомо. `base_controller` має два шляхи автентифікації,
# але WebSocket-handshake із браузера не несе `Authorization` (обмеження
# WebSocket API, не Rails), а всі підписки в цьому дереві народжуються в
# Phlex-компонентах дашборда. Гілка під нативний WS-клієнт була б недосяжним
# кодом із дня написання; коли такий клієнт зʼявиться, він упаде ГУЧНО на
# `reject_unauthorized_connection`, а не пройде тихо.
module ApplicationCable
  class Connection < ActionCable::Connection::Base
    # Ідентичність — рядок входу (`Session`): знищений рядок рве сокет (`Session#close_sockets`), тож відкликання діє на
    # ОДИН пристрій. Ідентифікований самим користувачем, він рвався б на всіх: перемикання контексту на ноутбуці гасило б
    # стрім і на телефоні.
    identified_by :login

    # ⚠️ Цей метод робить cookie носієм ідентичності на сокеті — а отже НЕСУЧОЮ
    # стає перевірка, якої тут не видно: `allow_request_origin?` в
    # `ActionCable::Connection::Base`. Доти сокет не ніс жодної ідентичності, і
    # cross-site WebSocket hijacking не давав атакеру нічого; тепер чужа сторінка,
    # відкрита жертвою, ходила б на `/cable` з її cookie. Захист стоїть за
    # замовчуванням (`allow_same_origin_as_host` = true, forgery protection
    # увімкнена, `production.rb` не задає `allowed_request_origins` взагалі й
    # покладається саме на same-origin, а `assume_ssl` вирівнює схему) — але це
    # означає, що `disable_request_forgery_protection = true` чи широкий
    # `allowed_request_origins` перестали бути нешкідливим послабленням.
    def connect
      self.login = Session.from_cookie(session_data) || reject_unauthorized_connection
    end

    private

      # ⚠️ Сам `ActionDispatch::Session::CookieStore` читає через
      # `request.cookie_jar.signed_or_encrypted`, і саме це було б дослівним
      # дзеркалом. Тут `encrypted` — з двох причин, і обидві варто знати.
      # (1) Вони ТОТОЖНІ, поки є `secret_key_base` (`signed_or_encrypted` віддає
      #     `encrypted` саме за цієї умови), а він у нас обовʼязковий —
      #     `config/initializers/master_key_strength_check.rb` не дає завантажитись
      #     без нього. Тобто розбіжність досяжна лише в застосунку, який і так
      #     не бутиться.
      # (2) `ActionCable::Connection::TestCookieJar` визначає `signed` і
      #     `encrypted`, але `signed_or_encrypted` — НІ. З дослівним дзеркалом
      #     спека на цей файл штатним харнесом не пишеться взагалі, тобто вибір
      #     стояв між точнішим рядком і можливістю мати гейт.
      # Серіалізатор cookie — `:json`, тож ключі СЕСІЇ рядкові, не символьні.
      def session_data
        cookies.encrypted[Rails.application.config.session_options[:key]] || {}
      end
  end
end
