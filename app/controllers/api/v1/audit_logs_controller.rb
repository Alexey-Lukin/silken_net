# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class AuditLogsController < BaseController
      before_action :authorize_admin!

      # GET /audit_logs
      # Журнал дій адміністраторів для запобігання фроду та помилкам
      def index
        @logs = readable_audit_logs
                  .includes(:user)
                  .recent.order(id: :desc)

        # Фільтрація
        filters = list_filters(:user_id, :action_type)
        @logs = @logs.by_action(filters[:action_type])
        @logs = @logs.by_user(filters[:user_id])

        @pagy, @logs = pagy(@logs, limit: 50, client_limit: 100)

        respond_to do |format|
          format.json do
            render json: {
              data: AuditLogBlueprint.render_as_hash(@logs, view: :index),
              pagy: pagy_metadata(@pagy)
            }
          end
          format.html do
            preload_people_named_in(@logs)
            render_dashboard(
              title: I18n.t("audit_logs.index_title"),
              component: AuditLogs::Index.new(
              logs: @logs, pagy: @pagy,
              filters: filters
            )
            )
          end
        end
      end

      # GET /audit_logs/:id
      def show
        @log = readable_audit_logs
                 .includes(:user)
                 .find(params[:id])

        respond_to do |format|
          format.json do
            render json: AuditLogBlueprint.render(@log, view: :show)
          end
          format.html do
            render_dashboard(
              title: I18n.t("audit_logs.show_title", id: @log.id),
              component: AuditLogs::Show.new(log: @log)
            )
          end
        end
      end

      private

      # Лише людей: поліморфний `includes` на весь список тягнув би дерева й шлюзи заради номера, який і так у рядку.
      def preload_people_named_in(logs)
        ActiveRecord::Associations::Preloader.new(records: logs.select { _1.auditable_type == "User" }, associations: :auditable).call
      end

      # [SEC.25 Ф2] Журнал acting-організації — ПЛЮС глобальний системний ланцюг для
      # super_admin.
      #
      # `organization_id: nil` в `audit_logs` не «запис без організації», а окремий
      # ланцюг: туди `Auditable` пише org-less дії, зокрема зміни `SystemParameter`
      # (governance-константи). Доти super_admin бачив саме його — не порожнечу й не
      # крос-тенант, — бо його власний `organization_id` теж `nil`, тож фільтр збігався
      # випадково. Під acting-org він дістав би id організації й **тихо втратив би
      # доступ до системного ланцюга**, і жоден тест не почервонів би: Pundit тут не
      # викликається взагалі (скоуп ручний), а власна політика була мертвим кодом і
      # знята ⚖️ 2026-07-31 разом із рештою дев'яти. ✅ Відтоді сторож існує —
      # `audit_logs_controller_spec` пінить видимість системного ланцюга під
      # super_admin (доти тут стояло «super_admin-спеки немає»: спеку написали, а
      # речення про її відсутність лишили).
      #
      # Org-admin глобального ланцюга не бачить — як і раніше.
      # [ARCH.83, присуд founder 2026-08-13] Банг тут кидав РЯДКОМ РАНІШЕ, ніж
      # `<< nil` дав би super_admin'у системний ланцюг — тобто журнал governance-змін
      # був недосяжний своєму єдиному призначеному читачеві, доки той не всиновить
      # випадкового тенанта (і тоді ланцюг приклеювався до чужого журналу).
      # Присуд: третього, «першокласного» платформеного стану НЕ заводимо — застосовуємо
      # політику, вже ратифіковану для безтенантних ресурсів (`04_03 §3.1`): читач
      # рендериться, тенанта не вимагає. `AuditLog.none` — для актора без організації
      # і без ролі super_admin: у нього читабельних рядків справді нуль, і це вимір,
      # а не дефолт (⊥ [ARCH.84]).
      def readable_audit_logs
        org_ids = [ acting_organization&.id ].compact
        org_ids << nil if current_user.role_super_admin?
        return AuditLog.none if org_ids.empty?

        AuditLog.where(organization_id: org_ids)
      end
    end
  end
end
