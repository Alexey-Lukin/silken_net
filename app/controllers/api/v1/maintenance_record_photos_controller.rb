# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    # Окреме фото MaintenanceRecord: показ і видалення.
    # GET / DELETE /maintenance_records/:maintenance_record_id/photos/:id
    class MaintenanceRecordPhotosController < BaseController
      before_action :authorize_forester!
      before_action :set_record
      # [UI.6] Дзеркало гарда батьківського контролера, якого тут бракувало. Коміт, що
      # закрив «Forester #2 within the same org» на `edit`/`update`/`verify`, цього шляху
      # не торкнувся — а він мутує ТОЙ САМИЙ запис, тож будь-який форестер організації
      # видаляв фотодокази з чужого. Наслідок важчий за батьківський: там посадка мʼяка
      # (403), тут дія ПРОХОДИЛА — незворотно (`purge_later` → S3) і безслідно
      # (`MaintenanceRecord` поза `Auditable`-периметром, [SEC.28]).
      # Стоїть ПІСЛЯ `set_record`, бо читає `@record`. `except: :show`, а не `only: :destroy`:
      # новий екшен мусить народитись під гардом, а не без нього.
      before_action :authorize_record_mutation!, except: :show
      before_action :set_photo
      # [SEC.28] Стоїть ПІСЛЯ `set_photo` і ПЕРЕД `destroy`: відмова мусить статися до
      # того, як щось незворотне почалось.
      before_action :guard_evidence_purge!, except: :show

      # 🔴 [SEC.18 · DPIA M7] Єдині двері до байтів фото: маршрути Active Storage вимкнено
      # (`draw_routes`, `config/application.rb`). Періметр той самий, що в сторінки запису, —
      # лісник своєї організації. Оригінал їде з EXIF свідомо (⚖️ 2026-08-20), мініатюра
      # (`?variant=thumb`) — без метаданих.
      #
      # 🔴 Сесію цей екшен читає, але назад не пише — форма гема (`ActiveStorage::DisableSession`).
      # Cookie в нас їде з кожною відповіддю, що читала сесію (`expire_after`), а мініатюр на сторінці
      # до шести: запізніла повертала вхід після «Вийти» й попередню організацію після перемикання.
      def show
        request.session_options[:skip] = true
        file = params[:variant] == "thumb" ? @photo.variant(:thumb).processed : @photo.blob

        send_data file.download,
                  filename: file.filename.to_s,
                  type: file.content_type_for_serving,
                  disposition: file.forced_disposition_for_serving || "inline"
      end

      def destroy
        # 🔴 [SEC.28] Слід ПЕРЕД знищенням, і він мусить нести ІДЕНТИЧНІСТЬ блоба,
        # а не сам факт. Підстава конкретна: доказ після `purge_later` не
        # відновити, тож запис «фото видалено» дав би нуль для розслідування —
        # чим саме він був, встановити вже нічим. Імʼя, розмір і checksum
        # лишаються єдиною ниткою, якою знищений блоб можна звірити із зовнішньою
        # копією (польовий телефон, експорт, лист).
        #
        # 🔒 [SEC.37] Гард вище читав рядок раніше, і підпис міг лягти між ними — тож замок питають ще
        # раз, під `with_lock`, і вкладення зникає в тій самій транзакції. Байти — після коміту: джоба,
        # що випередила б його, застала б вкладення живим і мовчки лишила файл.
        removed = @record.with_lock do
          next false if @record.evidence_locked?

          record_audit_trail_for_purge!
          @photo.delete
          # [E.20] Набір фото — частина свідчення, тож хто зняв кадр, той запис правив.
          @record.update_columns(edited_by_ids: @record.edited_by_ids | [ current_user.id ])
          @record.touch
        end
        return refuse_evidence_purge unless removed

        destroy_file_later
        # ⚠️ `format.any`, а не `format.json`, — у кожному `respond_to` цього контролера: по фото
        # приходять і як по картинку (`Accept: image/*`, `.jpg`), а формат без гілки стає
        # `UnknownFormat` → 500 «збій ядра», навіть коли фото вже знищено.
        respond_to do |format|
          format.any { render json: { message: I18n.t("flash.maintenance.photo_deleted") }, status: :ok }
          # 303, не 302 [UI.7]: `fetch` конвертує 301/302 у GET лише для POST, а
          # DELETE зберігає — тож браузер перевидавав би DELETE на сторінку запису,
          # де зареєстровано лише GET. Найгірша форма симптому саме тут: фото вже
          # знищене НЕЗВОРОТНО (`purge_later` → S3), а користувач бачить помилку.
          format.html do
            redirect_to maintenance_record_path(@record),
                        status: :see_other,
                        success: I18n.t("flash.maintenance.photo_deleted")
          end
        end
      end

      private

      # Кадр уже знято, і слід каже «знищено»: 500 від мовчазного Redis повідомив би про збій виконаної дії,
      # яку й повторити нічим. Файл дожене `UnattachedBlobSweepWorker`.
      def destroy_file_later
        @photo.blob.purge_later
      rescue RedisClient::Error => e
        Rails.logger.error "🛑 [SEC.28] Знищення файла ##{@photo.blob_id} не поставлено (#{e.class}: #{e.message}) — дожене свіп."
        SilkenNet::SentryReport.capture(e, extra: { blob_id: @photo.blob_id })
      end

      # [SEC.28] ⚖️ Присуд founder: доказ не має СТРОКУ зберігання — він має ГАРД
      # (форма з ратифікованої доктрини гаманця, `Wallet#guard_mrv_evidence!`, — гаманець знято зрізом W1). Умова
      # живе на моделі — `MaintenanceRecord#evidence_locked?` — бо її читають ТРИ місця;
      # тут лише посадка.
      #
      # 🔴 Підстава виміряна: `purge_later` запис НЕ
      # зберігає, тож зняте ОСТАННЄ фото лишало `repair`/`installation` назавжди
      # невалідним: `photos_required_for_critical_actions` оголошено без `on:`, тобто
      # біжить на кожному наступному `save`, і полагодити запис уже нічим. Виправлення робиться ДОДАВАННЯМ
      # кадру, не зняттям — як і на кожній іншій доказовій поверхні платформи.
      # 🔴 [E.20, 2026-08-24] Предикат ЗАМКА — `evidence_locked?`, не
      # `evidence_backed?`: другий відповідає на питання «чи фото обовʼязкові на
      # кожен save», і `biomass_extraction` туди входити не може (зачепило б системний `update` після підпису).
      # Доти замок успадковував ту межу, тож доказ, обовʼязковий на створенні заявки
      # на вилучення біомаси, знімався наступним кліком — а саме на ньому стоїть
      # незворотне оголошення загибелі дерева.
      def guard_evidence_purge!
        refuse_evidence_purge if @record.evidence_locked?
      end

      def refuse_evidence_purge
        # [SEC.37] Під підписом «додайте виправлений кадр» — неправда: запис замерз цілком.
        message = I18n.t(@record.attested? ? "flash.maintenance.photo_attested_locked" : "flash.maintenance.photo_evidence_locked")
        respond_to do |format|
          format.any { render json: { error: message }, status: :unprocessable_content }
          format.html do
            redirect_to maintenance_record_path(@record), status: :see_other, error: message
          end
        end
      end

      # Формула — не тут: дім = `MaintenanceRecord#mutable_by?`, той самий предикат, що
      # читає батьківський гард і що фільтрує кнопку в `PhotoCard`.
      #
      # ⚠️ Посадка ведеться на сторінку ЗАПИСУ, а не на index (як у батька): кнопка «×»
      # живе саме на `show`, тож викидати з неї глядача не було б за що. Після [UI.9]
      # базовий `render_forbidden` уже вміє HTML, але веде на СТОРІНКУ відмови —
      # інше дієслово, тож локальний `respond_to` лишається; спільна лише JSON-половина.
      #
      # ⚠️ Тут доти стояла «чесна межа: `alert:` тут НЕ бачить ніхто» — знято
      # [SEC.25]: `DashboardLayout` тепер рендерить `flash`, тож посадка більше не
      # мовчазна. Досяжність гілки лишається малою: не-автор кнопки вже не бачить,
      # тож сюди приходять лише зкрафтлений запит або гонка «сторінка відрендерена
      # → право відкликано».
      # [SEC.28] Викликається ДО `purge_later`: після нього `@photo.blob` уже
      # може бути в дорозі до знищення, і метадані нема з чого зібрати.
      # ⚠️ Організація береться з `acting_organization` (SEC.25 Ф2), не з
      # `current_user.organization`: super_admin працює в контексті однієї
      # організації за раз, і слід мусить нести саме контекст дії.
      # 🔴 `AuditLog.create!`, а НЕ штатний `record_audit_trail!` — і підстава та
      # сама, що вже задокументована в `organizations_controller#record_switch!`,
      # лише сильніша. Хелпер іде через `record_async!` → `AuditLogWorker`, тобто
      # ставить джобу в чергу: «слід перед знищенням» там означало б порядок
      # ВИКЛИКУ, а не порядок ПЕРСИСТЕНЦІЇ. При зупиненому Sidekiq фото зникло б
      # незворотно, а сліду не лишилось би взагалі — тобто асинхронний запис
      # відтворює РІВНО ту пару властивостей, проти якої SEC.28 і стоїть.
      # `create!` пише рядок синхронно, і `before_create :compute_chain_hash`
      # вбудовує його в tamper-evident ланцюг тут-таки.
      #
      # ⚠️ Викликається ДО `purge_later`: після нього блоб уже в дорозі до
      # знищення, і метадані нема з чого зібрати.
      # ⚠️ Організація — з `acting_organization` (SEC.25 Ф2), не з
      # `current_user.organization`: super_admin працює в контексті однієї
      # організації за раз, і ланцюг будується per-org.
      # ⚠️ Без `&.` СВІДОМО, обидва рази — safe-navigation тут створила б
      # непокривані nil-плечі на гілках, недосяжних за побудовою (той самий клас,
      # що вже коштував гілкового покриття раніше). `ActiveStorage::Attachment`
      # має `belongs_to :blob` обовʼязковим, тож блоба без блоба не буває; а
      # `acting_organization!` — оголошений контракт (SEC.25 Ф2), і його виняток
      # чесніший за тихий `nil` у полі, за яким будується per-org ланцюг.
      def record_audit_trail_for_purge!
        blob = @photo.blob

        AuditLog.create!(
          user_id: current_user.id,
          organization_id: acting_organization!.id,
          action: "maintenance_photo_purged",
          auditable_type: @record.class.name,
          auditable_id: @record.id,
          ip_address: request.remote_ip,
          user_agent: request.user_agent,
          # ⚖️ [SEC.18, founder 2026-11-04] `filename` знято: вільний текст із пристрою
          # техніка (імʼя, дата, місце) у рядку, який не переписується ніколи. Нитку до
          # зовнішньої копії знищеного несе `checksum` — хеш ВМІСТУ, і він звіряється
          # незалежно від того, як ту копію назвали.
          metadata: {
            attachment_id: @photo.id,
            byte_size: blob.byte_size,
            checksum: blob.checksum,
            content_type: blob.content_type
          }
        )
      end

      def authorize_record_mutation!
        return if @record.mutable_by?(current_user)

        respond_to do |format|
          format.any { render_forbidden_json }
          format.html do
            redirect_to maintenance_record_path(@record), status: :see_other, error: I18n.t("errors.api.forbidden")
          end
        end
      end

      def set_record
        org_cluster_ids = acting_organization!.clusters.select(:id)

        @record = MaintenanceRecord.where(
          "(maintainable_type = 'Tree' AND maintainable_id IN (?)) OR " \
          "(maintainable_type = 'Gateway' AND maintainable_id IN (?))",
          Tree.where(cluster_id: org_cluster_ids).select(:id),
          Gateway.where(cluster_id: org_cluster_ids).select(:id)
        ).find(params[:maintenance_record_id])
      end

      # [SEC.25 Ф4] Досяжно подвійним кліком по «×»: `purge_later` асинхронний, тож
      # другий клік (або друга відкрита вкладка) приходить на вже знятий доказ.
      # Посадка та сама, що в сусіднього гарда цього ж контролера — сторінка
      # запису, де живе кнопка.
      def set_photo
        @photo = @record.photos.find(params[:id])
      rescue ActiveRecord::RecordNotFound
        respond_to do |format|
          format.any { render json: { error: I18n.t("flash.maintenance.photo_not_found") }, status: :not_found }
          format.html do
            redirect_to maintenance_record_path(@record),
                        status: :see_other,
                        error: I18n.t("flash.maintenance.photo_not_found")
          end
        end
      end
    end
  end
end
