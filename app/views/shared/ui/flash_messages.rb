# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Views
  module Shared
    module UI
      # [SEC.25] Поверхня, якої в застосунку не було: `flash` ставився в 43 сайтах
      # (перерахунок 2026-08-01; «42» був недоліком запиту — греп за цілим виразом
      # не бачив форм, де kwarg стоїть на власному рядку) і не читався НІДЕ —
      # ані `DashboardLayout`, ані `AuthLayout` його не рендерили,
      # а kwarg'и трьох auth-компонентів заповнюються лише прямим рендером, тобто
      # після `redirect_to` не заповнюються ніким.
      #
      # 🔴 Обидва live-regions присутні в DOM ЗАВЖДИ, навіть порожні — це не стиль, а
      # умова роботи скрінрідера: регіон, вставлений у DOM РАЗОМ зі своїм вмістом, AT
      # не оголошує (вона слухає зміни всередині вже відомого їй регіону). Тому тут
      # рендеряться дві порожні коробки, а текст з'являється всередині них.
      #
      # ⚠️ **Точна межа цієї користі, бо перша редакція цього абзацу обіцяла більше,
      # ніж правда.** Порожня коробка рятує лише там, де вузол регіону ПЕРЕЖИВАЄ
      # оновлення — тобто на morph-візиті (редирект на ту саму адресу). На звичайній
      # навігації `PageRenderer` робить `document.body.replaceWith(newElement)`, тож
      # регіон приходить НОВИМ вузлом із текстом уже всередині, і для `role="status"`
      # оголошення не гарантоване. Рятує там лише спеціальна обробка `role="alert"`
      # (AT озвучує його й у початковій розмітці) — тобто ВІДМОВИ чутно завжди, а
      # буденне ПІДТВЕРДЖЕННЯ для незрячого на більшості шляхів лишається тихим.
      #
      # ✅ Саме тому категорій чотири, а не дві: розподіл по регіонах і Є формою
      # закриття цієї a11y-осі. Усе, що МУСИТЬ бути почуте — відмова (`error`) і
      # зміна безпекового стану (`security`), — їде в assertive, який AT озвучує
      # незалежно від того, прийшов вузол новим чи пережив оновлення. Ціна названа
      # чесно й прийнята: «збережено» може лишитись тихим, і це правильний обмін —
      # інакше довелось би або перебивати мовлення на кожен успіх, або дротувати
      # клієнтську вставку заради буденного підтвердження.
      #
      # 🔴 Ролі не взаємозамінні, і саме тому регіонів лишається ДВА при чотирьох
      # категоріях: APG прямо вимагає вживати assertive ощадливо — «успішно
      # збережено» не має права перебивати те, що людина читає.
      #
      # ⚠️ Свідомо БЕЗ таймера й без кнопки закриття. Це не спрощення: WCAG 2.2.1
      # («Timing Adjustable», рівень A) — критерій про ЧАСОВІ ЛІМІТИ, і поки ліміту
      # немає, вимога «дай вимкнути/подовжити» не виникає взагалі. Auto-dismiss тут
      # створив би зобов'язання, яких зараз просто не існує, а на мобільному
      # (`hover: none`) механізму паузи фізично нема — тобто пауза захищала б лише
      # тих, хто і так за столом. Повідомлення живе до наступної навігації — так само,
      # як уже роблять три auth-компоненти.
      #
      # ⚠️ Стеля, названа чесно: на сторінках, що приймають `broadcast_refresh`
      # (`clusters/show` · `alerts/index` · `telemetry/live_stream`), morph зітре це
      # повідомлення наступним refresh'ем. ⛔ Утримати його технічно МОЖНА (Turbo
      # підставляє власний `beforeNodeRemoved` → cancelable `turbo:before-morph-element`),
      # і тут доти стояло протилежне; але це свідоме won't-do: гард лишав би на екрані
      # підтвердження ПОПЕРЕДНЬОЇ дії при роботі пачкою, тобто брехав би. Там канал
      # підтвердження — СТАН (як `Alerts::Row` уже робить), не повідомлення; повний
      # розбір підстав — канон `04_04 §1`.
      class FlashMessages < ApplicationComponent
        # 🔴 ДВА регіони, ЧОТИРИ категорії — і це не той самий список під двома
        # іменами. Регіон тримає **a11y-контракт** (скільки live-region'ів знає
        # скрінрідер і як голосно кожен говорить), категорія — **семантику й тон**.
        # Розширювати треба саме категорії: четверо регіонів означали б четверо
        # окремих оголошень і зробили б «ощадливе assertive» неможливим.
        #
        # ⚠️ Id називає РЕГІОН, не категорію (`flash_assertive`/`flash_polite`).
        # Доти вони звались `flash_alert`/`flash_notice` — після розширення таке
        # ім'я брехало б: у «notice»-регіоні сидів би `pending`, а в «alert» —
        # `security`, яка помилкою не є.
        #
        # ⚠️ Порядок ЗНАЧУЩИЙ: assertive іде першим у DOM, і на цьому стоїть пін
        # «текст потрапив у правильний регіон» — інакше він був би тавтологією
        # (будь-який текст завжди після свого ж регіону).
        REGIONS = {
          "assertive" => { role: "alert",  live: "assertive", kinds: %w[error security] },
          "polite"    => { role: "status", live: "polite",    kinds: %w[success pending] }
        }.freeze

        # 🔴 Тон призначено так, щоб гучність і вигляд НЕ розходились. Найтонше
        # місце — `security`: вона їде в assertive (перебиває мовлення), тож
        # спокійний синій зробив би зрячому м'яку плашку там, де незрячому
        # обривають фразу. Бурштин узгоджує обидва канали, лишаючись НЕ помилкою —
        # зміна безпекового стану не є збоєм. Дзеркально `pending` дістає синій:
        # «прийнято, результату ще нема» — нейтральна інформація, не тривога.
        TONES = {
          "error"    => "border-status-danger bg-status-danger text-status-danger-text",
          "security" => "border-status-warning bg-status-warning text-status-warning-text",
          "success"  => "border-status-success bg-status-success text-status-success-text",
          "pending"  => "border-status-info bg-status-info text-status-info-text"
        }.freeze

        # 🔴 ОДИН список істини, і він виведений, а не переписаний. Доти `normalize`
        # фільтрував по `TONES`, а рендер ішов по `REGIONS[:kinds]` — тобто дві
        # незалежні мапи, розходження між якими давало б рівно ту тиху втрату,
        # від якої ця поверхня й будувалась, лише з ВІДОМИМ ключем: категорія,
        # додана в тони й забута в регіоні, проходила б нормалізацію й не
        # рендерилась ніде. Тепер склад регіонів — єдине джерело, а відсутній тон
        # падає гучно (`TONES.fetch` → `KeyError`), а не мовчки.
        KNOWN_KINDS = REGIONS.values.flat_map { |config| config[:kinds] }.freeze

        # @param messages [Hash] `{"notice" => "…", "alert" => "…"}` — читає їх
        #   КОНТРОЛЕР (`render_dashboard`/`render_auth_page`) і передає сюди явно.
        #   Компонент навмисно НЕ звертається до `helpers.flash`: поза request-
        #   контекстом (компонентні спеки рендерять через `ApplicationController
        #   .renderer`, Turbo-броадкасти — взагалі без сесії) `helpers` дорівнює nil,
        #   тож читання амбієнтного стану зробило б компонент нерендерабельним там,
        #   де решта дерева рендериться нормально.
        def initialize(messages: {})
          @messages = normalize(messages)
        end

        def view_template
          div(class: "fixed inset-x-0 top-16 md:top-24 z-40 flex flex-col items-center gap-2 px-4 pointer-events-none") do
            REGIONS.each { |name, config| render_region(name, config) }
          end
          # Слова, яких застосунок сказати не може: запит до нього не дійшов чи не пішов або відповідь обірвалась дорогою.
          # Текст і тон готує він, а в assertive-регіон плашку кладе `application.js`.
          template(id: "submission_lost") { render_message("error", t("ui.flash_messages.submission_lost")) }
          template(id: "submission_refused") { render_message("error", t("ui.flash_messages.submission_refused")) }
          template(id: "submission_held") { render_message("error", t("ui.flash_messages.submission_held")) }
          template(id: "refresh_lost") { render_message("error", t("ui.flash_messages.refresh_lost")) }
        end

        private

        # Порожній регіон теж рендериться — див. шапку.
        #
        # ⚠️ Регіон перебирає ВСІ свої категорії, а не одну: `flash` за побудовою
        # може нести і змете з попереднього запиту, і поставлене в поточному, тож
        # `success` разом із `pending` — легальний стан. Читання одного значення
        # на регіон мовчки з'їло б друге повідомлення.
        def render_region(name, config)
          div(
            id: "flash_#{name}",
            role: config[:role],
            aria_live: config[:live],
            aria_atomic: "true",
            class: "w-full max-w-xl"
          ) do
            config[:kinds].each { |kind| render_message(kind) }
          end
        end

        # `turbo_temporary`: у знімок сторінки плашка не йде — «Назад» оголошував би давню дію за щойно зроблену.
        # Атрибут на САМІЙ плашці, не на регіоні: той мусить бути в DOM завжди.
        def render_message(kind, text = @messages[kind])
          return if text.blank?

          div(data: { turbo_temporary: true }, class: tokens(
            "p-3 border text-tiny uppercase tracking-widest text-center pointer-events-auto",
            TONES.fetch(kind)
          )) { text }
        end

        # `flash` приїжджає з `FlashHash` або звичайного Hash; ключі — рядки або
        # символи залежно від того, хто його ставив. Зводимо до рядків і лишаємо
        # тільки відомі категорії: невідомий ключ мовчки НЕ рендериться, бо для
        # нього немає ані ролі, ані тону — а вигадати їх означало б показати
        # повідомлення без семантики.
        #
        # 🔴 На цей мовчазний дроп НЕ можна покладатись як на сторожа міграції:
        # незареєстрована категорія гине на два шари вище — `redirect_to` викидає
        # невідомий kwarg ще до `flash`, тож сюди приїжджає порожньо, а не «щось
        # невідоме». Реєстрація (`add_flash_types`) живе у ДВОХ коренях —
        # `Api::V1::BaseController` і `ApplicationController` (спільного предка нема).
        def normalize(messages)
          return {} if messages.blank?

          messages.to_h.each_with_object({}) do |(kind, text), acc|
            key = kind.to_s
            acc[key] = text.to_s if KNOWN_KINDS.include?(key) && text.present?
          end
        end
      end
    end
  end
end
