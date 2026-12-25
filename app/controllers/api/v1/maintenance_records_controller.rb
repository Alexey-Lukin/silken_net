# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class MaintenanceRecordsController < BaseController
      # [SEC.36-B] Типи, що взагалі можуть бути ціллю запису (канон `04_03`: Tree
      # або Gateway). Перевіряється ДО звернення в БД — дзеркало SQL-рядків
      # `organization_scoped_records`.
      MAINTAINABLE_TYPES = %w[Tree Gateway].freeze

      include IdempotentRequest

      before_action :authorize_forester!
      before_action :set_record, only: [ :show, :edit, :update, :verify, :photos, :attest ]
      before_action :authorize_record_mutation!, only: [ :edit, :update, :verify ]

      # --- ЖУРНАЛ ВТРУЧАНЬ ---
      def index
        @records = organization_scoped_records
                     .includes(:user, { maintainable: :cluster }, photos_attachments: :blob)
                     .order(performed_at: :desc, id: :desc)

        # Запит, напис «відфільтровано» й посилання сторінок читають ОДИН перелік [UI.7]: масив і
        # половина цілі (тип без номера) не фільтрують і не заявляють про себе.
        filters = list_filters(:maintainable_type, :maintainable_id, :action_type, :verified,
                               :pending_attestation, :from, :to)
        target = filters.slice(:maintainable_type, :maintainable_id)
        if target.size == 2
          @records = @records.where(target)
        else
          filters = filters.except(*target.keys)
        end

        @records = @records.where(action_type: filters[:action_type]) if filters[:action_type]
        @records = @records.hardware_verified if filters[:verified]
        # [E.20] Черга «чекає на засвідчення»: заявки на біомасу без другої пари
        # очей. Без неї застрягла заявка була видима лише в Sidekiq DeadSet, тобто
        # платформа адресувала оператора числом, а не лісника, який ще може підписати.
        @records = @records.awaiting_attestation if filters[:pending_attestation]

        # [INPUT GUARD]: invalid ISO8601 dates passed to `where("performed_at >= ?")`
        # surface as `PG::InvalidDatetimeFormat` mid-query (HTTP 500). Parse and
        # validate once; if either bound is malformed, fail fast with 400 so the
        # client sees a clear error and Sentry doesn't see the noise.
        if params[:from].present?
          parsed_from = parse_iso8601_filter(params[:from])
          return render(json: { error: I18n.t("flash.maintenance.invalid_date", value: params[:from]) }, status: :bad_request) if parsed_from.nil?
          @records = if day_only?(params[:from])
            within_site_days(@records) { |zone| parsed_from.to_date.in_time_zone(zone).. }
          else
            @records.where("performed_at >= ?", parsed_from)
          end
        end

        if params[:to].present?
          parsed_to = parse_iso8601_filter(params[:to])
          return render(json: { error: I18n.t("flash.maintenance.invalid_date", value: params[:to]) }, status: :bad_request) if parsed_to.nil?
          @records = if day_only?(params[:to])
            within_site_days(@records) { |zone| ...parsed_to.to_date.next_day.in_time_zone(zone) }
          else
            @records.where("performed_at <= ?", parsed_to)
          end
        end

        @pagy, @records = pagy(@records, limit: 50)

        respond_to do |format|
          format.json do
            render json: {
              data: MaintenanceRecordBlueprint.render_as_hash(@records, view: :index),
              pagy: { page: @pagy.page, limit: @pagy.limit, count: @pagy.count, pages: @pagy.last }
            }
          end
          format.html do
            render_dashboard(
              title: I18n.t("maintenance.index_title"),
              component: Maintenance::Index.new(
                records: @records, pagy: @pagy,
                filters: filters
              )
            )
          end
        end
      end

      # --- НОВА ФОРМА ---
      def new
        @record = current_user.maintenance_records.build(maintainable: linked_target, ews_alert_id: params[:ews_alert_id])

        render_dashboard(
          title: I18n.t("maintenance.new_title"),
          component: Maintenance::Form.new(record: @record, site_time_zone: @record.site_time_zone)
        )
      end

      # --- ФІКСАЦІЯ ЗЦІЛЕННЯ ---
      # 🔴 [UI.18] Повтор подання, чия відповідь загубилась, не створює ДРУГОГО запису про те саме
      # втручання: журнал свідчив би про два там, де було одне, а видалити зайвий нічим. Ключ подання
      # живе в рядку запису, скоуп — автор: іншої стабільної координати до збереження немає.
      # Шукаємо ДО збереження — фото їдуть у сховище раніше за рядок, і самий індекс залив би їх
      # удруге. Індекс — на гонку: повтор, що прийшов під час вантаження, тут ще нічого не знаходить.
      def create
        return if refuse_missing_idempotency_key!(I18n.t("flash.maintenance.idempotency_required"))

        if (filed = already_filed)
          return render_already_filed(filed)
        end

        attrs = maintenance_params
        performed_at = attrs.delete(:performed_at)
        identifier = attrs.delete(:maintainable_identifier)
        @record = current_user.maintenance_records.build(attrs)
        @record.maintainable = target_by_identifier(identifier) if identifier
        @record.submission_key = submission_key
        verify_maintainable_within_organization!(@record)
        assign_performed_at!(@record, performed_at)

        if linked_alert_within_organization?(@record) && save_record
          message = outcome_message(@record, "record_created", otherwise: "ecosystem_updated")
          respond_to do |format|
            format.json do
              render json: {
                message: message,
                record: MaintenanceRecordBlueprint.render_as_hash(@record, view: :show)
              }, status: :created
            end
            format.html { redirect_to maintenance_record_path(@record), success: message }
          end
        else
          respond_to do |format|
            format.json { render_validation_error(@record) }
            format.html do
              render_dashboard(
                title: I18n.t("maintenance.create_error_title"),
                component: Maintenance::Form.new(
                  record: @record,
                  # `@record` is freshly `.build`-ed above; a failed `save` never
                  # persists anything (AR validation/callback failure = no DB write),
                  # so it is never `persisted?` here — no photos can exist yet.
                  existing_photos: [],
                  site_time_zone: @record.site_time_zone,
                  submission_key: params[:submission_key].to_s,
                  typed_identifier: identifier,
                  lost_photos: Array(attrs[:photos]).compact_blank.size
                ),
                # [SEC.25] Дзеркалить статус JSON-гілки: на `200` без редиректу Turbo
                # відповідь викидає, тож лісник у полі, чий запис не пройшов валідацію
                # (найчастіше — бракує обовʼязкового фото), не бачив НІЧОГО.
                status: :unprocessable_content
              )
            end
          end
        end
      rescue ActiveRecord::RecordNotUnique
        render_already_filed(already_filed || raise)
      end

      # --- ДЕТАЛІ ЗАПИСУ ---
      def show
        @pagy_photos, @photos = paginate_photos
        respond_to do |format|
          format.json { render json: MaintenanceRecordBlueprint.render_as_hash(@record, view: :show) }
          format.html do
            render_dashboard(
              title: I18n.t("maintenance.show_title", id: @record.id),
              # [UI.6] Актор проводиться явно: `show` бачить будь-який форестер org'и, а
              # `verify`/`edit`/видалення фото стоять за `authorize_record_mutation!`.
              component: Maintenance::Show.new(
                record: @record, photos: @photos, pagy_photos: @pagy_photos,
                current_user: current_user, site_time_zone: @record.site_time_zone,
                editors: @record.editors.to_a,
                # Після «×» Turbo бере з цієї сторінки лише фрейм галереї, а flash layout-а губить. Поза
                # фреймом його вже друкує layout — двічі не кажемо.
                gallery_notices: turbo_frame_request? ? flash.to_hash : {}
              )
            )
          end
        end
      end

      # --- ФОРМА РЕДАГУВАННЯ ---
      # GET /maintenance_records/:id/edit
      def edit
        # [SEC.37] Під підписом форма гарантовано відмовить на збереженні — тож і не
        # відкривається (застаріла вкладка чи прямий URL), а причина та сама, що в моделі.
        if @record.attested?
          return redirect_to maintenance_record_path(@record), status: :see_other,
                             error: I18n.t("activerecord.errors.models.maintenance_record.attributes.base.attested_record_frozen")
        end

        @pagy_photos, @photos = paginate_photos
        render_dashboard(
          title: I18n.t("maintenance.edit_title", id: @record.id),
          component: Maintenance::Form.new(
            record: @record,
            existing_photos: @photos,
            photos_pagy: @pagy_photos,
            # [UI.6] Актор — явно: галерея вирішує, чи показувати кнопку НЕЗВОРОТНОГО
            # видалення фотодоказу, і компонент більше не деривує це право з маршруту.
            current_user: current_user,
            site_time_zone: @record.site_time_zone
          )
        )
      end

      # --- ПАГІНАЦІЯ ФОТО (Turbo Frame Load More) ---
      # GET /maintenance_records/:id/photos?page=N
      def photos
        @pagy_photos, @photos = paginate_photos
        # [UI.6] `editable:` проводиться сюди ТЕЖ, і це найпідступніший із сайтів: без
        # нього дефолт `false` мовчки знімав би кнопку видалення на сторінках 2+ у самого
        # АВТОРА — тобто fail-closed бив би не по чужому, а по тому, хто має право.
        render Maintenance::PhotosPage.new(
          record: @record, photos: @photos, pagy: @pagy_photos,
          editable: @record.mutable_by?(current_user)
        )
      end

      # --- РЕДАГУВАННЯ ЗАПИСУ ---
      def update
        # [SEC.36-B] Той самий IDOR-гард, що й у `create`: `maintainable_id`/
        # `ews_alert_id` пермітяться і тут, а `set_record` скоупить ЗАПИС, не нову
        # ціль — без гарда власний запис можна було переприв'язати до чужого
        # дерева (→ EcosystemHealingWorker на чужому) або чужої тривоги.
        #
        # 🔴 [SEC.37] Фото ДОДАЮТЬСЯ, ніколи не замінюються: присвоєння `has_many_attached`
        # заміняє набір цілком, а форма шле прихований порожній `photos[]` на кожен save —
        # тож правка без файлів стирала доказ, а з файлом підміняла старі кадри повз
        # `guard_evidence_purge!` і повз слід в `AuditLog`. Знімає кадр лише кнопка «×».
        attrs = maintenance_params
        new_photos = Array(attrs.delete(:photos)).compact_blank
        performed_at_given = attrs.key?(:performed_at)
        performed_at = attrs.delete(:performed_at)
        identifier = attrs.delete(:maintainable_identifier)
        # [SEC.37] Цифри, які форма надрукувала (зона СТАРОЇ цілі), — до присвоєння цілі.
        # Повернуті без змін — момент не перечитується: інакше кожне повторне збереження
        # різало б секунди, осіння «друга» 03:30 ставала б першою, а зміна цілі перечитувала б
        # цифри старої зони в новій — і все це тихо рухало б `performed_at`.
        printed = @record.performed_at_site_digits
        @record.assign_attributes(attrs)
        @record.maintainable = target_by_identifier(identifier) if identifier
        verify_maintainable_within_organization!(@record)
        assign_performed_at!(@record, performed_at) if performed_at_given && performed_at != printed
        linked = linked_alert_within_organization?(@record)
        @record.add_photos(new_photos) if linked && new_photos.any?
        @record.record_editor(current_user)
        # Тривогу, яку запис закривав, а тепер не називає, воркер відкриє знову. Питаємо ДО збереження: після нього він міг
        # уже встигнути, і слова залежали б від гонки.
        reopened = linked && EwsAlert.closed_by_maintenance(@record).where.not(id: @record.ews_alert_id)
                                     .any? { |alert| alert.withdrawn_by?(@record) }

        if linked && save_record
          message = outcome_message(@record, "record_updated", also: ("alert_reopened" if reopened))
          respond_to do |format|
            format.json do
              render json: {
                message: message,
                record: MaintenanceRecordBlueprint.render_as_hash(@record, view: :show)
              }
            end
            format.html { redirect_to maintenance_record_path(@record), status: :see_other, success: message }
          end
        else
          respond_to do |format|
            format.json { render_validation_error(@record) }
            format.html do
              @pagy_photos, @photos = paginate_photos
              render_dashboard(
                title: I18n.t("maintenance.edit_title", id: @record.id),
                component: Maintenance::Form.new(
                  record: @record,
                  existing_photos: @photos,
                  photos_pagy: @pagy_photos,
                  current_user: current_user,
                  site_time_zone: @record.site_time_zone,
                  typed_identifier: identifier,
                  lost_photos: new_photos.size
                ),
                status: :unprocessable_content
              )
            end
          end
        end
      end

      # --- HARDWARE VERIFY (STM32 підтвердження) ---
      # [UI.7, ⚖️ 2026-08-20] Verify — це ЗВІРКА, не кнопка: прапорець ставиться
      # лише коли вузол справді вийшов в ефір ПІСЛЯ обслуговування
      # (`#hardware_pulse_confirmed?` — дім критерію на моделі). Доти update був
      # безумовний, тобто «залізне підтвердження» атестував той самий актор,
      # що вписує GPS руками, — другим кліком.
      # Guard-гілка контролера → `{ error: }` РЯДОК (не `errors:` масив —
      # контракт §25a: ключ відповіді сам називає гілку).
      #
      # 🔒 Звірка й запис — під одним замком і зі свіжого рядка: правка часу чи цілі, що лягла між ними,
      # дістала б позначку про роботу, якої в записі вже немає.
      def verify
        outcome = @record.with_lock do
          next :no_pulse unless @record.hardware_pulse_confirmed?

          @record.update(hardware_verified: true) ? :verified : :invalid
        end

        if outcome == :no_pulse
          message = I18n.t("flash.maintenance.hardware_pulse_missing",
                           minutes: (MaintenanceRecord::QUEEN_HOLD_S / 60.0).ceil)
          respond_to do |format|
            format.json { render json: { error: message }, status: :unprocessable_content }
            format.html { redirect_to maintenance_record_path(@record), error: message }
          end
          return
        end

        if outcome == :verified
          respond_to do |format|
            format.json do
              render json: {
                message: I18n.t("flash.maintenance.hardware_verified"),
                hardware_verified: true,
                record_id: @record.id
              }
            end
            format.html { redirect_to maintenance_record_path(@record), status: :see_other, success: I18n.t("flash.maintenance.hardware_verified") }
          end
        else
          # [SEC.25] Дзеркало форми успіху вище — доти невдала верифікація віддавала
          # патрульному JSON-блоб у браузер, тоді як успіх мав нормальний HTML-редирект.
          respond_to do |format|
            format.json { render_validation_error(@record) }
            format.html do
              redirect_to maintenance_record_path(@record),
                          error: @record.errors.full_messages.to_sentence
            end
          end
        end
      end

      # PATCH /maintenance_records/:id/attest
      # [E.20] Друга пара очей. ⛔ СВІДОМО поза `authorize_record_mutation!`: той
      # пускає АВТОРА (`user_id == actor.id`) або admin+, тобто рівно того, кого
      # тут треба відсікти — гард, скопійований із сусіда, легалізував би самозвіт.
      # Периметр тримають два інші: `authorize_forester!` (весь контролер) і
      # `set_record` через `organization_scoped_records`.
      def attest
        @record.attest!(current_user, seen_version: params.require(:content_version))

        respond_to do |format|
          format.json do
            render json: { message: I18n.t("flash.maintenance.attested"),
                           attested_by_id: @record.attested_by_id, record_id: @record.id }
          end
          format.html do
            redirect_to maintenance_record_path(@record), status: :see_other,
                        success: I18n.t("flash.maintenance.attested")
          end
        end
      rescue MaintenanceRecord::SelfAttestation
        message = I18n.t("flash.maintenance.self_attestation")

        respond_to do |format|
          format.json { render json: { error: message }, status: :forbidden }
          format.html { redirect_to maintenance_record_path(@record), status: :see_other, error: message }
        end
      rescue MaintenanceRecord::AlreadyAttested, MaintenanceRecord::ContentChanged => e
        # [SEC.37] 409, не 403: права в людини є — бракує стану: підпис уже стоїть чужий або зміст
        # змінився після того, як вона його відкрила. Редирект веде на сторінку вже з новим змістом.
        key = e.is_a?(MaintenanceRecord::ContentChanged) ? "content_changed" : "already_attested"
        message = I18n.t("flash.maintenance.#{key}")

        respond_to do |format|
          format.json { render json: { error: message }, status: :conflict }
          format.html { redirect_to maintenance_record_path(@record), status: :see_other, error: message }
        end
      end

      private

      # Ключ форми — приховане поле, один на всі її натискання; він старший за заголовок, який посередник
      # ставив би на кожен запит окремо (`service-worker.js`). Зберігаємо хеш: ключ — довільний рядок
      # клієнта, а індекс Postgres довгого не бере.
      def submission_key
        key = params[:submission_key].presence || request.headers["Idempotency-Key"].presence
        Digest::SHA256.hexdigest(key.to_s) if key
      end

      # ⛔ Без ключа не шукаємо: порожній він у кожного машинного запису.
      def already_filed
        current_user.maintenance_records.find_by(submission_key: submission_key) if submission_key
      end

      # Тривогу закриває воркер, уже після цієї відповіді, тож чи закриє — питаємо того самого, кого й він. Лишену
      # відкритою називаємо тут: інакше про неї знає тільки його лог.
      def outcome_message(record, done, otherwise: nil, also: nil)
        reason = record.ews_alert&.outlasts(record)
        tail = reason ? "alert_left_open.#{reason}" : otherwise
        [ done, tail, also ].compact.map { |key| I18n.t("flash.maintenance.#{key}") }.join(" ")
      end

      # `200`, а не `201`: цим запитом не створено нічого. І не `202`, як в `actuators#execute`, — там
      # наказ ще виконується, а тут робота вже завершена. Перша відповідь загубилась, тож про лишену тривогу кажемо й тут.
      def render_already_filed(record)
        message = outcome_message(record, "already_filed")

        respond_to do |format|
          format.json do
            render json: { message: message, record: MaintenanceRecordBlueprint.render_as_hash(record, view: :show) }
          end
          format.html { redirect_to maintenance_record_path(record), status: :see_other, success: message }
        end
      end

      # Рядок уже закомічено, а впала черга після нього: аналіз і дзеркало кадру гем ставить у
      # `after_commit` вкладення, повз нашу мітку зцілення. 500 тут означав би другий запис про ту
      # саму роботу. ⚠️ Це вже друга спроба дзеркала (перша — під час вантаження), третьої немає: копії
      # такого кадру в GCS не доробить ніхто, слід лише в лозі.
      def save_record
        @record.save_with_evidence
      rescue RedisClient::Error => e
        raise unless @record.persisted?

        Rails.logger.error "🛑 [ARCH.59] Запис ##{@record.id} збережено, але черга після коміту впала (#{e.class}: #{e.message})."
        SilkenNet::SentryReport.capture(e, extra: { maintenance_record_id: @record.id })
        true
      end

      # Сторінка фотодоказів для галереї. `photos_attachments`, не `photos` [SEC.37]: після
      # відхиленого `attach` у записі висять незбережені вкладення, і `photos` делегує вже не
      # в SQL, а в масив — `limit` там немає, тож невдала правка з фото давала 500. Порядок
      # явний: без нього кадр міг потрапити на дві сторінки або на жодну. За останню не перевозимо: фрейм
      # несе id СВОЄЇ сторінки, і чужого Turbo на його місце не покладе.
      def paginate_photos
        page, photos = pagy(@record.photos_attachments.includes(:blob).order(:id),
                            limit: Maintenance::PhotoGallery::PHOTOS_PER_PAGE, raise_range_error: false)
        [ page, photos.to_a ]
      end

      # Returns nil for malformed input, letting the caller produce a 400 instead
      # of leaking a server-side exception.
      #
      # `Time.zone.iso8601`, ніколи голий `Time.iso8601` [ARCH.92]: другий ігнорує
      # `config.time_zone` і читає зону ПРОЦЕСУ, тож `?from=2026-05-23T10:00:00`
      # (без суфікса) означав би різний момент на різних машинах — а це фільтр
      # НАД ЧУЖИМИ записами, тобто тихо віддавав би не ті рядки.
      #
      # ⚠️ Він же приймає дату-без-часу (`2026-05-23` → північ у зоні застосунку),
      # чого `Time.iso8601` не вміє — тобто фільтр за днем працює лише в цій формі. Межею сама ця
      # північ не стає: день читає `within_site_days`.
      def parse_iso8601_filter(raw)
        Time.zone.iso8601(raw.to_s)
      rescue ArgumentError
        nil
      end

      def day_only?(raw)
        !Date._iso8601(raw.to_s).key?(:hour)
      end

      # День без часу — доба ДІЛЯНКИ запису, та сама зона, в якій сторінка друкує момент [SEC.37], тож
      # у кожної зони організації межа своя. Блок дістає зону й віддає проміжок.
      def within_site_days(records)
        clusters = acting_organization!.clusters
        by_zone = clusters.distinct.pluck(:time_zone).map do |zone|
          records_on(clusters.where(time_zone: zone)).where(performed_at: yield(zone))
        end

        records.where(id: by_zone.reduce(MaintenanceRecord.none, :or).select(:id))
      end

      # [AUTHZ FIX]: Forester could edit/verify another forester's maintenance
      # record within the same org — the only check was `authorize_forester!`.
      # Restrict mutations to the author; admin+ keep the override for audit.
      #
      # [UI.6] Саму формулу перенесено в `MaintenanceRecord#mutable_by?`: доти вона жила
      # приватним методом контролера, тож ані компонент (кнопки `verify`/`edit`), ані
      # вкладений photos-контролер дістати її не могли — і обидва через це її не мали.
      def authorize_record_mutation!
        return if @record.mutable_by?(current_user)

        # [SEC.25] Усі три гейтовані екшени (`edit`/`update`/`verify`) мають HTML-шлях.
        # ⚠️ Цей `respond_to` НЕ став зайвим після [UI.9] (де базовий `render_forbidden`
        # дістав власну HTML-гілку): там посадка — СТОРІНКА відмови, тут свідомо мʼяка,
        # назад у список. Різні дієслова, тож і різні місця; спільна лише JSON-половина.
        respond_to do |format|
          format.json { render_forbidden_json }
          format.html do
            redirect_to maintenance_records_path, status: :see_other, error: I18n.t("errors.api.forbidden")
          end
        end
      end

      def set_record
        @record = organization_scoped_records
                    .includes(photos_attachments: :blob)
                    .find(params[:id])
      end

      # Обмежуємо доступ до записів лише організацією поточного користувача
      def organization_scoped_records
        records_on(acting_organization!.clusters)
      end

      def records_on(clusters)
        cluster_ids = clusters.select(:id)

        MaintenanceRecord.where(
          "(maintainable_type = 'Tree' AND maintainable_id IN (?)) OR " \
          "(maintainable_type = 'Gateway' AND maintainable_id IN (?))",
          Tree.where(cluster_id: cluster_ids).select(:id),
          Gateway.where(cluster_id: cluster_ids).select(:id)
        )
      end

      # [SEC IDOR]: maintainable_id/ews_alert_id надходять клієнтом через
      # mass-assignment — без перевірки форестер org-A подавав би
      # decommissioning/biomass_extraction на дерево org-B (→ EcosystemHealingWorker
      # ретайрить/оголошує мертвим чуже дерево) або гасив би
      # чужу ews-тривогу (її половина — `linked_alert_within_organization?`).
      # Дзеркало organization_scoped_records, застосоване ДО save.
      def verify_maintainable_within_organization!(record)
        # [SEC.36-B] Чужий тип відсікається ДО `record.maintainable`: коли allowlist
        # стояв ПІСЛЯ нього, пара «422 на неіснуючий id ⊥ 404 на існуючий» була
        # оракулом існування рядка в будь-якій таблиці, чий клас назвав клієнт.
        if record.maintainable_type.present? && MAINTAINABLE_TYPES.exclude?(record.maintainable_type)
          raise ActiveRecord::RecordNotFound
        end

        target = record.maintainable
        # Відсутній/неіснуючий maintainable — НЕ security-кейс: хай модельна
        # валідація (`belongs_to :maintainable` required) поверне 422, не 404.
        # Гард ловить лише ІСНУЮЧИЙ-але-чужий maintainable (cross-tenant IDOR).
        return if target.nil?

        raise ActiveRecord::RecordNotFound unless acting_organization!.clusters.exists?(id: target.cluster_id)
      end

      # Номер тривоги лісник вписує й руками, з паперового бланка: одрук вертає форму з усім
      # введеним і поміткою біля поля, а не 404 на її місці. 🔴 Чужа й неіснуюча тривога дають
      # ТУ САМУ відповідь — різниця була б оракулом існування. Решту помилок збирає `validate`:
      # `save` після відмови не кличеться, бо він стер би цю. Помилки самого номера з `validate`
      # відкидаються: модель читає й чужу тривогу, тож її «належить іншому дереву» і є тим оракулом.
      def linked_alert_within_organization?(record)
        return true if record.ews_alert_id.blank? || acting_organization!.ews_alerts.exists?(id: record.ews_alert_id)

        record.validate
        record.errors.delete(:ews_alert_id)
        record.errors.add(:ews_alert_id, :not_found_in_organization)
        false
      end

      # ⚖️ [SEC.37, founder 2026-10-25] Час без зони читається в зоні ДІЛЯНКИ цілі — і лише
      # після IDOR-гарда: зону мусить дати перевірена ціль, а не та, яку назвав клієнт. Рядок
      # зі зсувом (`Z`, `+03:00`) абсолютний за будь-якої зони. Без ділянки (новий запис із невідомою
      # ціллю, який однаково не пройде валідацію) — зона застосунку, тож 422-форма повертає ті самі
      # цифри, що вписали.
      # 🔴 Каст — ЯВНИЙ, усередині блоку: присвоєння AR лише запамʼятовує рядок і парсить його
      # ліниво, при першому читанні (валідація) — тобто вже поза `use_zone`, в UTC.
      def assign_performed_at!(record, raw)
        caster = MaintenanceRecord.type_for_attribute(:performed_at)
        record.performed_at = Time.use_zone(record.site_time_zone || Time.zone) { caster.cast(raw) }
      end

      # Лісник називає ціль номером пристрою: id рядка не друкує жоден його екран, а сусіднє число мовчки
      # поставило б роботу — і «Демонтаж» — іншому дереву. Шукаємо лише серед своїх, тож чужий номер і
      # неіснуючий дають ТУ САМУ помилку на полі.
      def target_by_identifier(identifier)
        organization = acting_organization!
        organization.trees.find_by(did: identifier) || organization.gateways.find_by(uid: identifier)
      end

      # Ціль із посилання (тривога, попередній запис): чужої форма не називає — ні номера її, ні зони.
      def linked_target
        organization = acting_organization!
        devices = params[:maintainable_type] == "Gateway" ? organization.gateways : organization.trees
        devices.find_by(id: params[:maintainable_id])
      end

      def maintenance_params
        params.require(:maintenance_record).permit(
          :maintainable_identifier, :maintainable_id, :maintainable_type, :ews_alert_id,
          :action_type, :notes, :performed_at,
          :labor_hours, :parts_cost,
          # [E.20] Писач `biomass_yield_kg` — інакше форма пропонує «Вилучення
          # біомаси» у випадайці, а модель вимагає поле, якого на формі немає:
          # лісник дістає 422 про величину, яку ввести нічим. ⚠️ Безпечно лише
          # ПОВЕРХ інваріантів заявки (`photo_required_for_biomass_claim` +
          # `biomass_claim_is_one_way`): без них це відкривало б подання
          # незворотного оголошення загибелі дерева без жодного доказу.
          :biomass_yield_kg,
          # ⛔ `:hardware_verified` сюди НЕ повертати [UI.7]. Дім критерію —
          # `MaintenanceRecord#hardware_pulse_confirmed?`, і його сенс у тому, що
          # це ЄДИНИЙ канал, якого технік не контролює. Клієнтський ключ робив
          # прапорець самоатестацією: `verify` гейтований пульсом, а `create`/
          # `update` писали те саме поле напряму — тобто гард стояв на одних
          # дверях із трьох. Єдиний писач тепер — екшен `verify`.
          :latitude, :longitude,
          photos: []
        )
      end
    end
  end
end
