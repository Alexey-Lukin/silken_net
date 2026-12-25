# SPDX-License-Identifier: AGPL-3.0-or-later
module Maintenance
  class Form < ApplicationComponent
    # Уся форма їде одним запитом, а Cloudflare Free ріже тіло на 100 МБ; лишок — на поля й обгортку. Його сторінку 413
    # людина не побачила б: Turbo на неї перезавантажує форму разом з уведеним. Тож зайве спиняє браузер
    # (`application.js`), а решту фото додають наступною правкою — вони лише дописуються.
    PHOTO_BYTES_PER_SAVE = 99_000_000

    # @param record [MaintenanceRecord] the record to edit/create
    # @param existing_photos [Array<ActiveStorage::Blob>] pre-loaded first page of photos (max 6, eager-load in controller)
    # @param photos_pagy [Pagy, nil] пагінація ВСІХ фото запису: розмір першої сторінки — не їх
    #   кількість, і форма казала «6 фото» там, де їх десять (додати одинадцяте — 422)
    # 🔴 [UI.6] `current_user:` з дефолтом `nil` — fail-CLOSED: компонент рендерить
    # ГЕЙТОВАНУ й НЕЗВОРОТНУ дію (кнопку видалення фотодоказу, `purge_later` у S3 —
    # [SEC.28]), а доти віддавав її літеральним `editable: true`, тобто не знав про
    # актора взагалі й не міг знати. Транзитивно це було безпечно (галерею дістають
    # лише `edit` і невдалий `update`, обидва за `authorize_record_mutation!`), але
    # безпека трималась на маршруті викликача, а не на власному контракті —
    # і саме таку залежність правило UI.5/UI.6 і забороняє.
    # @param site_time_zone [ActiveSupport::TimeZone, nil] зона ділянки цілі [SEC.37] — подає
    #   контролер (компонент запитів не робить); `nil` — ціль ще невідома
    # @param submission_key [String, nil] ключ відхиленого подання; щойно відкрита форма родить власний
    # @param typed_identifier [String, nil] номер пристрою з відхиленого подання — вертається як набраний
    # @param lost_photos [Integer] скільки кадрів несло відхилене подання: поле файлу назад не заповнюється,
    #   тож мовчки виправлений запис ліг би без доказу
    def initialize(record:, existing_photos: [], photos_pagy: nil, current_user: nil, site_time_zone: nil,
                   submission_key: nil, typed_identifier: nil, lost_photos: 0)
      @record = record
      @editing = @record.persisted?
      @existing_photos = existing_photos
      @photos_pagy = photos_pagy
      @current_user = current_user
      @site_time_zone = site_time_zone
      @submission_key = submission_key.presence || SecureRandom.uuid
      @typed_identifier = typed_identifier
      @lost_photos = lost_photos
    end

    def view_template
      div(class: "max-w-3xl mx-auto") do
        render_existing_photos

        form_with(
          model: @record,
          multipart: true,
          class: "space-y-8 p-8 border border-gaia-border bg-gaia-surface shadow-sm dark:shadow-none"
        ) do |f|
          render_form_header
          # За ним сервер упізнає друге натискання тієї самої форми (`maintenance_records#create`).
          input(type: "hidden", name: "submission_key", value: @submission_key) unless @editing

          # [SEC.25] Зведення стоїть ПЕРЕД полями. Доти воно рендерилось останнім —
          # нижче кнопки «Update», тобто причина відмови лежала за межами екрана
          # рівно тоді, коли людина дивиться на кнопку, яка щойно не спрацювала.
          render Views::Shared::UI::ErrorSummary.new(messages: @record.errors.full_messages)

          # --- РЯДОК 1: Target + EWS ---
          div(class: "grid grid-cols-2 gap-6") do
            # Тип каже сам номер (DID ⊥ UID), тож окремого поля для нього немає.
            field_container(f, :maintainable_identifier, t(".target")) do |aria|
              f.text_field :maintainable_identifier,
                           value: @typed_identifier || @record.maintainable&.display_identifier,
                           class: input_classes, placeholder: "SNET-0000002A", **aria
            end
            field_container(f, :ews_alert_id, t(".ews_association")) do |aria|
              f.number_field :ews_alert_id, class: input_classes,
                             placeholder: t(".ews_placeholder"), **aria
            end
          end

          # --- РЯДОК 2: Action + Timestamp ---
          div(class: "grid grid-cols-2 gap-6") do
            field_container(f, :action_type, t(".action_type")) do |aria|
              # [I18N.1] Мітка — з дому, ЗНАЧЕННЯ лишається сирим токеном: у select'і
              # обидва роди вжитку стоять в одному літералі, і сплутати їх коштує
              # зламаного сабміту, а не англійського слова.
              f.select :action_type,
                offered_action_types.map { |k| [ MaintenanceRecord.action_type_label(k), k ] },
                { prompt: t(".action_prompt") },
                class: input_classes, **aria
            end
            field_container(f, :performed_at, t(".performed_at")) do |aria|
              hint_id = f.field_id(:performed_at, :zone)
              describedby = [ aria.dig(:aria, :describedby), hint_id ].compact.join(" ")
              f.datetime_local_field :performed_at,
                value: performed_at_site_value,
                class: input_classes, **aria.deep_merge(aria: { describedby: describedby })
              p(id: hint_id, class: "text-micro text-gaia-text-muted") { performed_at_zone_hint }
            end
          end

          # --- НОТАТКИ ---
          field_container(f, :notes, t(".notes")) do |aria|
            f.text_area :notes, rows: 4, class: input_classes,
                        placeholder: t(".notes_placeholder"), **aria
          end

          # -----------------------------------------------------------------------
          # OpEx ФІНАНСОВИЙ ОБЛІК
          # -----------------------------------------------------------------------
          div(class: "border border-gaia-border p-4 space-y-4") do
            p(class: "text-mini uppercase tracking-widest text-gaia-text-muted mb-2") { t(".opex.heading") }
            div(class: "grid grid-cols-2 gap-6") do
              field_container(f, :labor_hours, t(".opex.labor_hours")) do |aria|
                f.number_field :labor_hours, step: 0.5, min: 0, class: input_classes,
                               placeholder: "e.g. 2.5", **aria
              end
              field_container(f, :parts_cost, t(".opex.parts_cost")) do |aria|
                f.number_field :parts_cost, step: 0.01, min: 0, class: input_classes,
                               placeholder: "e.g. 150.00", **aria
              end
            end
          end

          # -----------------------------------------------------------------------
          # GPS КООРДИНАТИ (Anti-Sofa-Repair Protocol)
          # -----------------------------------------------------------------------
          div(class: "border border-gaia-border p-4 space-y-4") do
            p(class: "text-mini uppercase tracking-widest text-gaia-text-muted mb-2") { t(".gps.heading") }
            div(class: "grid grid-cols-2 gap-6") do
              field_container(f, :latitude, t(".gps.latitude")) do |aria|
                f.number_field :latitude, step: 0.000001, class: input_classes,
                               placeholder: "49.428500", **aria
              end
              field_container(f, :longitude, t(".gps.longitude")) do |aria|
                f.number_field :longitude, step: 0.000001, class: input_classes,
                               placeholder: "32.062000", **aria
              end
            end
          end

          # -----------------------------------------------------------------------
          # AFTERLIFE ECONOMY — вилучення біомаси
          # -----------------------------------------------------------------------
          # [E.20] Поле стоїть у формі БЕЗУМОВНО, а не зʼявляється за вибором типу:
          # умовний показ вимагав би Stimulus-контролера, тоді як єдиний його виграш —
          # сховати один рядок від пʼяти інших типів дії. Ціна протилежного промаху
          # більша: без поля випадайка пропонує «Вилучення біомаси», а модель вимагає
          # величину, яку ввести нічим (`validates … if: :action_type_biomass_extraction?`).
          #
          # 🔴 Підказка називає ЦІНУ подання, і це несуче, а не ввічливість: за цим
          # записом стоїть незворотна дія — оголошення дерева мертвим
          # (`declare_deceased!`, термінальний).
          # ⚖️ [E.20, 2026-08-25] Вона за ПІДПИСОМ (`MaintenanceRecord#attest!`),
          # не за сабмітом — тож текст мусить називати саме засвідчення точкою
          # незворотності, інакше він лякає раніше часу й водночас недоговорює,
          # що саме підпис убиває дерево.
          # ⚠️ Рамка НЕЙТРАЛЬНА (як в OpEx/GPS), попередження несе ТЕКСТ підказки.
          # Панель видима завжди, тож постійно-червона рамка була б тривогою на
          # кожному записі про підмітання листя — і до першого справжнього вилучення
          # біомаси її вже ніхто б не бачив. Сенс несе статичний дискримінатор.
          div(class: "border border-gaia-border p-4 space-y-4") do
            p(class: "text-mini uppercase tracking-widest text-gaia-text-muted mb-2") { t(".afterlife.heading") }
            p(class: "text-micro text-status-danger-accent mb-3") { t(".afterlife.hint") }
            field_container(f, :biomass_yield_kg, t(".afterlife.yield_kg")) do |aria|
              f.number_field :biomass_yield_kg, step: 0.01, min: 0, class: input_classes,
                             placeholder: "e.g. 320.50", **aria
            end
          end

          # -----------------------------------------------------------------------
          # ФОТОДОКАЗИ (Evidence Protocol — Trust Protocol)
          # -----------------------------------------------------------------------
          div(
            class: "border border-gaia-border p-4 space-y-4",
            id: "photo_upload_section"
          ) do
            p(class: "text-mini uppercase tracking-widest text-gaia-text-muted") { t(".evidence.heading") }
            p(class: "text-micro text-gaia-text-muted mb-3") do
              t(".evidence.hint")
            end
            if @lost_photos.positive?
              p(class: "text-tiny text-status-warning-accent") { t(".evidence.chosen_lost", number: @lost_photos) }
            end

            # Без `direct_upload:` — той шлях писав у сховище ДО валідацій і без входу [SEC.27].
            field_container(f, :photos, t(".evidence.attach_photos")) do |aria|
              f.file_field :photos,
                multiple: true,
                accept: "image/jpeg,image/png,image/webp,image/heic,image/heif",
                data: { max_bytes: PHOTO_BYTES_PER_SAVE, too_large: t(".evidence.too_large") },
                class: "w-full bg-gaia-input-bg border border-gaia-input-border text-gaia-input-text p-3 font-mono text-xs " \
                       "file:mr-3 file:border file:border-gaia-border file:bg-gaia-surface-sunken " \
                       "file:text-gaia-primary-strong file:text-mini file:uppercase file:px-3 file:py-1 " \
                       "focus-visible:border-gaia-primary-strong outline-none transition-all", **aria
            end
          end

          # ⛔ Поля `hardware_verified` тут НЕ буде [UI.7]. Прапорець ставиться
          # виключно екшеном `verify`, і лише коли вузол вийшов в ефір після роботи
          # й подання (`MaintenanceRecord#hardware_pulse_confirmed?`). Чекбокс
          # у формі редагування давав тому самому технікові поставити «залізо
          # підтвердило» власною рукою — тобто рівно ту самоатестацію, проти якої
          # предикат і будували.

          # --- SUBMIT ---
          div(class: "pt-6 flex items-center gap-4") do
            f.submit(
              @editing ? t(".submit.update") : t(".submit.create"),
              class: "flex-1 py-4 bg-gaia-primary/10 border border-gaia-primary-strong text-gaia-primary-strong " \
                     "uppercase text-xs tracking-widest hover:bg-gaia-primary hover:text-gaia-primary-text " \
                     "transition-all cursor-pointer shadow-sm"
            )
            if @editing
              a(
                href: maintenance_record_path(@record),
                class: "px-4 py-4 border border-gaia-border text-gaia-text-muted hover:text-gaia-primary-strong " \
                       "uppercase text-mini tracking-widest transition-all"
              ) { t(".cancel") }
            end
          end
        end
      end
    end

    private

    # Галерея стоїть ПОЗА `form_with`, і це несуче, а не компонування.
    #
    # Кожна картка фото рендерить `button_to`, тобто `<form>` усередині `<form>`.
    # HTML такого не допускає: парсер викидає внутрішню форму, а її дітей —
    # `_method=delete` і токен — переносить у ЗОВНІШНЮ. Далі зовнішня форма несе
    # `_method` двічі («patch», «delete»), і при Rack-парсингу виграє останнє.
    # Наслідок був подвійний: кнопка «Update» летіла в `DELETE /maintenance_records/:id`,
    # якого не існує (`only:` без `:destroy`) — тобто форма редагування запису
    # З БУДЬ-ЯКИМ ФОТО не зберігалась узагалі, — а «×» сабмітив зовнішню форму
    # замість власної. Виміряно spec-сумісним HTML5-парсером, не виведено. [UI.7]
    #
    # ✅ [UI.6] Тепер явний предикат замість літерала — форма питає ТУ САМУ модель, що
    # й `authorize_record_mutation!` (`MaintenanceRecord#mutable_by?`), тож право
    # більше не деривується з маршруту. Без актора (`nil`) галерея нередагована —
    # fail-closed, а не «як зазвичай».
    def render_existing_photos
      return unless @editing && @existing_photos.any?

      div(class: "mb-8") do
        render Maintenance::PhotoGallery.new(
          record: @record,
          photos: @existing_photos,
          pagy: @photos_pagy,
          editable: @record.mutable_by?(@current_user)
        )
      end
    end

    def render_form_header
      div(class: "flex justify-between items-center mb-2") do
        h3(class: "text-tiny uppercase tracking-[0.5em] text-gaia-text-muted") do
          @editing ? t(".header.edit", id: @record.id) : t(".header.new")
        end
        # [I18N.1] Власний ключ, НЕ show.hardware.pending: там «очікує апаратної
        # верифікації», тут «тип запису ще не обрано» — колізія значень.
        span(class: "text-micro text-gaia-text-muted font-mono") { @record.maintainable_type&.upcase || t(".header.type_pending") }
      end
      # [E.20] Ціна правки чужого запису — до збереження, а не зниклою кнопкою після нього.
      if @editing && @current_user && @current_user.id != @record.user_id
        p(class: "text-micro text-status-warning-accent mb-4") { t(".foreign_record_warning") }
      end
      hr(class: "border-gaia-border mb-6")
    end

    # [UI.3] `form.label`, не голий `label` — той не має `for=`, тож AT не звʼязує
    # підпис із полем, а клік по підпису не фокусує ввід. `id` уже генерує білдер
    # (`form_with model:` → `maintenance_record_*`), тож уся робота — передати
    # атрибут. Рукописних `id` у формі не лишилось — усі мітки йдуть білдером.
    # [UI.3] Блок дістає ARIA-атрибути ПОЛЯ — інакше `aria-invalid` нікуди
    # поставити: контрол рендерить викликач, а не цей хелпер. Порожній хеш на
    # валідному полі, тож `**aria` у викликача безпечний завжди.
    # ⚖️ [SEC.37, founder 2026-10-25] Цифри поля — час ДІЛЯНКИ: сервер прочитає їх у тій самій
    # зоні. Без відомої ділянки «зараз» не підставляється — будь-яка зона тут дала б тихий зсув
    # на різницю зон; уже вписаний момент (422 без цілі) друкується в зоні, у якій його прочитали.
    # «Зараз» — лише щойно відкритій формі: у відхиленій друге натискання подало б його за час візиту.
    def performed_at_site_value
      zone = @site_time_zone || Time.zone
      moment = @record.performed_at || (Time.current if @site_time_zone && @record.errors.empty?)
      moment&.in_time_zone(zone)&.strftime(MaintenanceRecord::SITE_TIME_INPUT_FORMAT)
    end

    # [E.20] «Демонтаж» — лише новим записом (`MaintenanceRecord#decommissioning_is_filed_once`): правка
    # його не пропонує, бо сервер відмовить. Уже поданий демонтаж свій тип, звісно, показує.
    def offered_action_types
      types = MaintenanceRecord.action_types.keys
      return types if !@editing || @record.action_type_was == "decommissioning"

      types - [ "decommissioning" ]
    end

    def performed_at_zone_hint
      return t(".performed_at_zone_unknown") unless @site_time_zone

      t(".performed_at_zone", zone: @site_time_zone.tzinfo.identifier)
    end

    # Помилка про ціль живе на асоціації, а на формі ціль — це номер: без цього поле, у якому
    # одрук, лишалось би єдиним непозначеним.
    def field_error_messages(form, attribute)
      super(form, attribute == :maintainable_identifier ? :maintainable : attribute)
    end

    def field_container(form, attribute, label_text, &)
      div(class: "space-y-2") do
        form.label attribute, label_text, class: "text-mini uppercase tracking-widest text-gaia-label"
        yield(field_error_attrs(form, attribute))
        render_field_error(form, attribute)
      end
    end

    def input_classes
      "w-full bg-gaia-input-bg border border-gaia-input-border text-gaia-input-text p-3 font-mono text-xs " \
      "focus-visible:border-gaia-primary-strong focus-visible:ring-0 outline-none transition-all"
    end
  end
end
