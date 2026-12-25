# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class OrganizationsController < BaseController
      # Тільки Адміни Океану (super_admin) мають доступ до глобального реєстру Кланів
      before_action :authorize_super_admin!

      # --- ПЕРЕЛІК КЛАНІВ (The Hierarchy View) ---
      def index
        @pagy, @organizations = pagy(Organization.includes(:clusters).order(:name))

        respond_to do |format|
          format.json do
            render json: {
              data: OrganizationBlueprint.render_as_hash(@organizations, view: :index),
              pagy: pagy_metadata(@pagy)
            }
          end
          format.html do
            render_dashboard(
              title: I18n.t("organizations.index_title"),
              # [UI.6] Не-bang свідомо: цей реєстр — єдина сторінка, досяжна
              # super_admin'у ще ДО того, як він обрав контекст (перший вхід за
              # seeds іде без організації). Bang тут зачинив би саме ті двері,
              # заради яких сторінку й відкривають.
              component: Organizations::Index.new(
                organizations: @organizations,
                pagy: @pagy,
                acting_organization: acting_organization
              )
            )
          end
        end
      end

      # --- ПРОФІЛЬ ОРГАНІЗАЦІЇ (Deep Audit) ---
      def show
        @organization = Organization.find(params[:id])
        @clusters = @organization.clusters

        @performance = {
          monitored_trees: @organization.cached_trees_count
          # ⊕ [DOC-T.131 · W1] `carbon_minted` (ARCH.103) знято разом із мінтом.
        }

        respond_to do |format|
          format.json do
            render json: {
              organization: OrganizationBlueprint.render_as_hash(@organization, view: :show),
              clusters: ClusterBlueprint.render_as_hash(@clusters),
              performance: @performance
            }
          end
          format.html do
            render_dashboard(
              title: I18n.t("organizations.show_title", name: @organization.name),
              component: Organizations::Show.new(
                organization: @organization,
                clusters: @clusters,
                performance: @performance,
                acting_organization: acting_organization
              )
            )
          end
        end
      end

      # --- ПЕРЕМИКАННЯ КОНТЕКСТУ (SEC.25 Ф2) ---
      # POST /organizations/:id/switch
      #
      # Привілейована дія: super_admin входить у контекст чужої організації й далі
      # працює в ньому як звичайний її адміністратор. Права при цьому НЕ ростуть —
      # росте видимість, і саме тому слід обов'язковий.
      def switch
        # Перемикання має сенс лише на сесійному (браузерному) запиті: носій контексту —
        # cookie-сесія, якої Bearer-клієнт не носить за побудовою. Без цього гарду виклик
        # через Bearer тихо завів би нову сесію, віддав 200 — і не змінив НІЧОГО, бо
        # клієнт її не понесе. No-op, що виглядає як успіх, гірший за чесну відмову.
        return render_forbidden unless current_login

        organization = Organization.find(params[:id])

        record_switch!(organization)
        session[:acting_org_id] = organization.id
        # Вкладки, відкриті до перемикання, тягли б далі стріми попередньої організації; втративши сокет, решта вкладок цього
        # браузера перечитує себе вже в новій, а стрічка телеметрії каже, що застаріла (`application.js`).
        #
        # 🔴 Підписане імʼя стріму це НЕ відкликає (детермінований HMAC без TTL): хто зберіг токен, слухатиме стару
        # організацію й далі. Механізм є (`Organization#rotate_stream_epoch!`, [SEC.25 Ф3]), але тут він свідомо не
        # смикається: ротація — подія рівня організації, і перемикання одного адміна перезавантажило б усіх її глядачів.
        # Межа привілею тут не перетинається — super_admin має доступ до обох організацій. Тобто це context-hygiene, а
        # не витік (`04_03 §3.1`).
        current_login.close_sockets

        respond_to do |format|
          format.json { render json: { acting_organization_id: organization.id } }
          # `root_path` тепер СПРАВЖНІЙ [ARCH.77]: корінь оголошено на верхньому
          # рівні, а не всередині `namespace :api → :v1`. Доти top-level хелпера не
          # існувало взагалі, і ця гілка кидала `NoMethodError`, який ловив
          # `rescue_from StandardError` — тобто перемикання відбувалось (аудит,
          # сесія, сокети), а користувач бачив 500. Невидимо це було рівно тому, що
          # жоден приклад її не виконував.
          # 303, не 302 [UI.7]. ⚠️ Не тому, що 302 тут зламався б — для POST і
          # браузер, і `fetch` віддають GET на обох кодах; правило [UI.7] купувалось
          # на DELETE, який метод зберігає. Причина вужча й чесна: дієслово екшена
          # може змінитись, а `see_other` — єдина конвенція редиректу після мутації,
          # записана в цьому дереві (`sessions#destroy`, `photos#destroy`).
          # [SEC.25 Ф3] Доти перемикання було НІМИМ: єдиним каналом підтвердження
          # лишався індикатор у топ-барі, тобто для скрінрідера зміна тенант-контексту
          # не оголошувалась узагалі. Категорія `success` (polite), не `security`:
          # перемикання — рутинна дія super_admin'а, і assertive перебивав би мовлення
          # на кожному кліку, всупереч APG-правилу «assertive ощадливо», яке тримає
          # сам компонент. Індикатор лишається несучим — він показує стан ПОСТІЙНО,
          # тоді як повідомлення живе один запит.
          format.html do
            redirect_to root_path,
                        status: :see_other,
                        success: I18n.t("flash.organizations.context_switched", name: organization.name)
          end
        end
      end

      private

      # 🔴 Запис ЗАВЖДИ передує мутації сесії — і саме тому тут `AuditLog.create!`, а
      # не `record_audit_trail!`. Штатний хелпер іде через `AuditLog.record_async!` →
      # `AuditLogWorker.perform_async`, тобто ставить джобу в чергу: «перед мутацією»
      # там означало б лише порядок ВИКЛИКУ, а не порядок ПЕРСИСТЕНЦІЇ — при зупиненому
      # Sidekiq перемикання відбулось би, а сліду не лишилось би взагалі. `create!`
      # пише рядок синхронно, і `before_create :compute_chain_hash` вбудовує його в
      # tamper-evident ланцюг тут-таки.
      #
      # `organization_id` — та організація, КУДИ входять: ланцюг будується per-org
      # (`AuditLog.verify_chain_integrity`), тож слід має лежати в журналі саме тієї
      # організації, чиї дані читатимуть. Інакше вона побачила б наслідки дій без
      # запису про те, хто прийшов.
      # ⛔ [SEC.36, ⚖️ founder 2026-11-04] БЕЗ `from_organization_id`: це id ЧУЖОГО
      # тенанта, а журнал незмінний і адмін цільової організації читає його блоб на
      # показі запису. Розслідуванню вистачає факту перемикання і того, ХТО прийшов
      # (`user_id`); «звідки» — властивість сесії співробітника, не цієї організації.
      def record_switch!(organization)
        AuditLog.create!(
          user_id: current_user.id,
          organization_id: organization.id,
          action: "acting_organization_switched",
          auditable_type: "Organization",
          auditable_id: organization.id,
          ip_address: request.remote_ip,
          user_agent: request.user_agent
        )
      end
    end
  end
end
