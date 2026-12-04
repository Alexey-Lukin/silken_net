# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class ContractsController < BaseController
      # Тільки автентифіковані користувачі; видимість — `NaasContractPolicy::Scope` (організація запиту)

      # --- ПОРТФЕЛЬ КОНТРАКТІВ (Registry + Dashboard) ---
      # GET /contracts
      def index
        # [UI.8] `cluster: :ews_alerts` знято разом із `active_threats?`: після зняття
        # того ключа тривоги кластера тут не читає НІХТО — JSON віддає `cluster` лише
        # як `{id, name}`, а `Contracts::Index` бере `contract.cluster&.name`. Прелоад
        # без читача — це зайвий запит на кожен рендер списку.
        # [UI.7] Той самий гард, що вже стоїть у `#stats` нижче — і з тієї самої
        # підстави: `naas_contracts.organization_id` це `NOT NULL`, тож без нього
        # актор без організації діставав 200 із порожнім портфелем замість чесного
        # «немає контексту» (`04_03 §3.1`, політика (1)).
        acting_organization!
        scope = policy_scope(NaasContract).includes(:organization, :cluster)
        @pagy, @contracts = pagy(scope)
        # ⊕ [DOC-T.131 · W1] Емісію кластерів (`cluster_emission` рядка, `total_minted` героя,
        # `#show`-леджер, `total_tokens_minted` і доларова оцінка `attested_value_usd` у `#stats`)
        # знято разом із мінтом.

        respond_to do |format|
          format.json do
            render json: {
              # ⛔ Лише СХЕМНІ імена: `as_json(only:)` аліаси МОВЧКИ ігнорує (виміряно —
              # через аліас вартість контракту роками не їхала в цю відповідь).
              data: @contracts.map { |contract|
                contract.as_json(
                  only: [ :id, :status, :total_service_fee ],
                  include: {
                    cluster: { only: [ :id, :name ] },
                    organization: { only: [ :id, :name ] }
                  }
                )
              },
              pagy: pagy_metadata(@pagy)
            }
          end
          format.html do
            # Агрегати — ЛИШЕ для Phlex-дашборду, тож і рахуються лише в HTML-гілці:
            # JSON-запит не платить за SQL-агрегати, яких не друкує (клас ARCH.90 —
            # «хто платить за гілку, яка нічого не показує»).
            @stats = {
              total_contracted: scope.sum(:total_service_fee),
              # [ОПТИМІЗАЦІЯ]: SQL агрегація замість перебору масиву в Ruby
              cluster_health: calculate_cluster_health_for_scope(scope)
            }
            render_dashboard(
              title: I18n.t("contracts.index_title"),
              component: Contracts::Index.new(contracts: @contracts, stats: @stats, pagy: @pagy)
            )
          end
        end
      end

      # --- ДЕТАЛІ КРЕДИТНОЇ ЛІНІЇ (Deep Audit) ---
      # GET /contracts/:id
      def show
        @contract = find_contract(params[:id])

        respond_to do |format|
          format.json do
            render json: {
              # [ARCH.103] `only:` явний — доти тут був ГОЛИЙ `as_json`, тобто кожна
              # майбутня колонка публікувалась автоматично, а мертва `emitted_tokens`
              # їхала назовні як факт про гроші. Емісія героя — окремим ключем нижче,
              # бо вона belongs КЛАСТЕРУ, не контракту.
              # ⚖️ [SEC.36, founder 2026-11-04] Критерій переліку — не «живі колонки
              # схеми», а стеля #58a: те, що цей глядач бачить на БУДЬ-ЯКІЙ своїй
              # сторінці. `hadron_asset_id` і `cancelled_at` не друкує жодна — знято.
              # ⊕ [DOC-T.131 · W1] `cluster_emission` і `emission_history` знято разом із мінтом.
              contract: @contract.as_json(
                only: [ :id, :organization_id, :cluster_id, :total_service_fee, :start_date,
                        :end_date, :status, :cancellation_terms, :created_at, :updated_at ]
              ),
              # [ARCH.103] Три голі деференси `@contract.cluster.*` зведено в один дім,
              # спільний із HTML-панеллю застави. ⚠️ Гарда на «немає кластера» тут НЕМА
              # і не треба: `cluster_id` це `NOT NULL` у схемі ⊕ `belongs_to` без
              # `optional:` — стан недосяжний на обох шарах.
              backing_asset: backing_asset_for(@contract)
            }
          end
          format.html do
            render_dashboard(
              title: I18n.t("contracts.show_title", id: @contract.id),
              component: Contracts::Show.new(contract: @contract)
            )
          end
        end
      end

      # --- ФІНАНСОВА АНАЛІТИКА (Повністю відновлено) ---
      # GET /contracts/stats
      def stats
        # [SEC.25 Ф2] Ручний гард «нема організації → 403» тут стояв доти й тепер
        # недосяжний: `acting_organization!` кидає раніше. Це не втрата, а вирівнювання
        # — 403 означає «тобі заборонено», тоді як насправді користувач просто без
        # організації, і решта дашборду відповідає на це 422 з `code: "no_organization"`.
        organization = acting_organization!
        cluster_health = calculate_cluster_health(organization)

        render json: {
          total_contracted: organization.naas_contracts.sum(:total_service_fee),
          # [ARCH.84] Скаляр лишається тим, що описує клієнтський контракт (`04_03 §5.14б`,
          # шкала 0..1) — але тепер він **nullable**: `null` = не виміряно, і це не
          # те саме, що виміряний 0.0. Дві ноги покриття додано, бо саме вони не
          # дають прочитати середнє по одному кластеру як твердження про сто.
          cluster_health: cluster_health.average,
          clusters_measured: cluster_health.measured,
          clusters_total: cluster_health.total
        }
      end

      private

      # [UI.7] Банг ПЕРЕД скоупленим `find`: без нього актор без організації діставав
      # `404` — тобто чужа за формою відповідь («такого контракту немає») на власне
      # питання про контекст. Гард розводить два різні стани, які скоуплений `find`
      # згортав в один.
      def find_contract(id)
        acting_organization!
        policy_scope(NaasContract).find(id)
      end

      # [ARCH.84] Обчислення — One-Home `Cluster.health_coverage`; шкала 0..1.
      #
      # ⛔ Голого `rescue → 1.0` тут БІЛЬШЕ НЕМА, і це не косметика: він ловив КОЖЕН
      # `StandardError` і віддавав «ідеальне здоров'я». Виміряно — з `PG::StatementInvalid`
      # усередині метод повертав `1.0`, тобто аварія БД звітувала замовникові бездоганний
      # ліс. Виняток тепер іде драбиною `rescue_from` `BaseController`, як усе інше.
      def calculate_cluster_health(org)
        org.health_coverage
      end

      # [ARCH.84] Множина — КЛАСТЕРИ з-під цих контрактів, а не рядки контрактів.
      #
      # 🔴 Доти стояло `contracts.joins(:cluster).average(...)`, тобто середнє, зважене
      # за КІЛЬКІСТЮ КОНТРАКТІВ: кластер із трьома паперами важив утричі. Присуд дала не
      # смакова оцінка, а власний підпис картки — `sub:` цього `StatCard` каже
      # «**Avg Cluster Health**», тобто обіцяє середнє по кластерах. Виміряно на фікстурі
      # «здоровий кластер з 1 контрактом ⊥ мертвий з 3»: стара форма 0.3, чесна 0.5.
      # ⚠️ `unscope(:includes, :select)` несучий: викликач подає релацію з
      # `includes(cluster: :ews_alerts)`, і без зняття Rails перетворює її на
      # `eager_load` (LEFT JOIN), після чого `select(:cluster_id)` віддає не той
      # стовпець — підзапит тихо порожніє, а картка показує «не виміряно» на
      # виміряному фонді. Спіймано прикладом, не ревʼю.
      def calculate_cluster_health_for_scope(contracts)
        Cluster.health_coverage(Cluster.where(id: cluster_ids_for_scope(contracts)))
      end

      # `unscope(:includes, :select)` тут не косметика — без нього підзапит тягне eager-load
      # і власний список стовпців, тобто тихо порожніє (спіймано прикладом, не ревʼю).
      def cluster_ids_for_scope(contracts)
        contracts.unscope(:includes, :select).select(:cluster_id)
      end

      # Дзеркало HTML-панелі застави (`Contracts::Show#render_backing_asset_panel` робить
      # `return unless cluster`): без кластера блоку НЕМАЄ, а не «є з нулями».
      #
      # [UI.8] `active_threats?` — One-Home предиката, а НЕ інлайн-вираз: доти ця відповідь
      # несла ДВА пороги на одне питання — тут `unresolved.any?` (будь-яка severity), а
      # HTML-гілка ТОГО САМОГО екшена малювала вогник за `Cluster#active_threats?` (лише
      # critical). Ширший поріг ніколи не обирали свідомо — він приїхав латкою під виклик,
      # заведений тижнем раніше за сам метод; вужчий канонізований (`04_01 §Cluster`).
      def backing_asset_for(contract)
        cluster = contract.cluster

        {
          cluster_health: cluster.health_index,
          active_trees: cluster.active_trees_count,
          active_threats: cluster.active_threats?
        }
      end
    end
  end
end
