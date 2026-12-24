# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Api
  module V1
    class ActuatorsController < BaseController
      include IdempotentRequest

      before_action :authorize_forester!
      before_action :set_cluster, only: [ :index ]
      before_action :set_actuator, only: [ :show, :execute ]
      before_action :set_command, only: [ :command_status ]

      # --- РЕЄСТР ВИКОНАВЧИХ ВУЗЛІВ ---
      def index
        @pagy, @actuators = pagy(@cluster.actuators.includes(:gateway, :commands).order(:id))

        respond_to do |format|
          format.json do
            render json: {
              # [SEC.36 ⚖️ 2026-09-07] Сиблінг `show` у ЦЬОМУ Ж файлі — і саме тому
              # він вижив: свіп «де я застосував» його не бачить, бачить лише свіп
              # «хто ще належить до класу» ([`00_08 §4`]).
              data: ActuatorBlueprint.render_as_hash(@actuators),
              pagy: pagy_metadata(@pagy)
            }
          end
          format.html do
            active_count = @cluster.actuators.where(state: :active).count
            # Картка даних не добирає (`04_04 §6.4`), тож остання команда на
            # актуатор збирається тут — із уже преloaded асоціації, без нового
            # запиту. Ключ сортування складений: при однаковому `created_at`
            # (bulk-`insert_all` ставить один `now` на весь чанк) порядок
            # розсуджує `id`, інакше «остання команда» недетермінована.
            last_commands = @actuators.to_h { |a| [ a.id, a.commands.max_by { |c| [ c.created_at, c.id ] } ] }
            render_dashboard(
              title: I18n.t("actuators.index_title", name: @cluster.name),
              component: Actuators::Index.new(cluster: @cluster, actuators: @actuators, pagy: @pagy, active_count: active_count, last_commands: last_commands)
            )
          end
        end
      end

      # --- ДЕТАЛЬНИЙ АУДИТ ВУЗЛА ---
      def show
        # [UI.3] `includes(:user)` — сторінка друкує автора КОЖНОЇ з двадцяти
        # команд (`cmd.user&.first_name`), тож без прелоаду це двадцять запитів;
        # виміряно 2026-08-19: чотири команди давали пʼять `SELECT users`.
        # `.to_a` — бо компонент читає колекцію ДВІЧІ (`.first` для картки, потім
        # `.each` для історії), і на relation це два однакових SELECT'и.
        @commands = @actuator.commands.includes(:user).order(created_at: :desc, id: :desc).limit(20).to_a

        respond_to do |format|
          # [SEC.36 2026-09-06] `history` доти віддавав СИРІ моделі — усі 17 колонок
          # `actuator_commands`, включно з `idempotency_token`. 🔑 Рішення про форму
          # цієї моделі вже ухвалене В ЦЬОМУ Ж ФАЙЛІ: `command_status` (документований
          # ендпоінт #49) перелічує одинадцять полів ЯВНО і токен свідомо не пускає —
          # тож дефектом було не «немає контракту», а те, що `show` його не взяв.
          # Беремо той самий перелік ⊕ `completed_at`: його друкує HTML-таблиця того ж
          # екшена, а звужувати JSON нижче за показане — дзеркальна помилка того ж класу.
          # ✅ [SEC.36 ⚖️ founder 2026-09-07] Ключ `actuator:` БІЛЬШЕ НЕ СИРИЙ — присуд
          # ухвалено, і `ActuatorBlueprint` узяв рівно той перелік, який друкує
          # `Actuators::Card` HTML-гілки цього ж екшена. Стеля — у шапці блупринта.
          format.json do
            render json: {
              actuator: ActuatorBlueprint.render_as_hash(@actuator),
              history: @commands.map do |cmd|
                {
                  id: cmd.id,
                  actuator_id: cmd.actuator_id,
                  status: cmd.status,
                  priority: cmd.priority,
                  command_payload: cmd.command_payload,
                  duration_seconds: cmd.duration_seconds,
                  issued_at: cmd.created_at,
                  sent_at: cmd.sent_at,
                  executed_at: cmd.executed_at,
                  completed_at: cmd.completed_at,
                  error_message: cmd.error_message,
                  expires_at: cmd.expires_at
                }
              end
            }
          end
          format.html do
            render_dashboard(
              title: I18n.t("actuators.show_title", device_type: @actuator.device_type_label.upcase),
              component: Actuators::Show.new(actuator: @actuator, commands: @commands)
            )
          end
        end
      end

      # --- ПРЯМЕ ВИКОНАННЯ КОМАНДИ ---
      # [IDEMPOTENCY FIX]: POST /actuators/:id/execute requires Idempotency-Key header
      # for JSON requests. This prevents duplicate physical actuations caused by network retries
      # (e.g., a forester's mobile client in a forest with poor connectivity).
      # Протокол цілком — `IdempotentRequest` (один дім на обидва майданчики).
      def execute
        # Скоуп — сам АКТУАТОР: об'єкт існує до запиту, тож він і є стабільною
        # координатою. `202 Accepted` на повторі — бо наказ виконується
        # асинхронно (edge забирає його поллом), тобто на момент відповіді робота
        # ще НЕ завершена. ⊥ Сиблінг `maintenance_records#create` віддає `200 OK`:
        # там робота вже завершена, і «Accepted» брехало б про стан. Розбіжність
        # свідома — не «уніфікувати».
        return if handle_idempotency!(
          scope: "actuator:#{@actuator.id}",
          error: I18n.t("flash.actuators.idempotency_required"),
          replay_status: :accepted
        )

        # [ARCH.75, ⚖️ founder 2026-10-24] Шлюз на обслуговуванні чи несправний — відмова
        # ДО запису, з поясненням: доти `create!` проходив, а `dispatch_to_edge!` або нічого
        # не помічав (обслуговування), або наказ добивав прибиральник (`faulty`) — тоді як
        # людина вже прочитала «поставлено в чергу».
        # ⛔ Override сюди НЕ входить (ARCH.58): його створення гасить чергу
        # (`cancel_pending_for_actuator!`), і відмова лишила б живим OPEN, що чекає
        # повернення шлюзу, — тобто зупинка була б заборонена рівно тоді, коли вона потрібна.
        if @actuator.gateway.refuses_commands? && !override_payload?
          message = I18n.t(@actuator.gateway.faulty? ? "flash.actuators.gateway_faulty" : "flash.actuators.gateway_maintenance")
          respond_to do |format|
            format.json { render json: { error: message }, status: :conflict }
            format.html { redirect_to actuator_path(@actuator), status: :see_other, error: message }
          end
          return
        end

        # [ARCH.58] In-flight гард НЕ поширюється на override (STOP/EMERGENCY_*):
        # інакше оператор не може подати аварійну зупинку саме тоді, коли в черзі
        # щось є — тобто в єдиному сценарії, заради якого override існує. Сам
        # override далі скасовує pending (`cancel_pending_for_actuator!`), тож
        # «дві команди в польоті» тут — хіба два одночасні STOP. Дзеркало винятку в
        # `ActuatorCommand#dispatch_to_edge!`; без обох половин STOP лишався
        # недосяжним — модельну ми відкрили, а контролер віддавав 409.
        # `live_pending`, а НЕ `pending`: протермінований наказ матеріалізує свій
        # кінець лише при poll-видачі, тож на мертвому шлюзі труп інакше тримав би
        # 409 назавжди — і TTL цього не лікує, бо гард його не бачить.
        if @actuator.commands.live_pending.exists? && !override_payload?
          # [SEC.25 Ф4] Тригер буденний — подвійний клік по `button_to` в
          # `Actuators::Card` (жоден Stimulus його не дебаунсить), і браузерний
          # клік НЕ несе `Idempotency-Key`, тож 400-гард його не перехоплює:
          # цей 409 і був єдиною відмовою, яку форестер тут бачив — сирим JSON.
          # ⚠️ Посадка на сторінку актуатора — свідомий компроміс, а не «там, де
          # кнопка»: `Actuators::Card` рендериться у ДВОХ місцях (`show` і `index`),
          # тож клік зі списку приземляється на картку одного пристрою. Це прийнятно
          # (сторінка релевантна дії й показує стан наказу), але не «повернення на
          # місце»; повернути точно можна лише через `redirect_back`, який тягне
          # відкриту вісь open-redirect-санітизації.
          respond_to do |format|
            format.json do
              render json: { error: I18n.t("flash.actuators.command_in_flight") }, status: :conflict
            end
            format.html do
              redirect_to actuator_path(@actuator),
                          status: :see_other,
                          error: I18n.t("flash.actuators.command_in_flight")
            end
          end
          return
        end

        @command = @actuator.commands.new(
          user: current_user,
          command_payload: params[:action_payload],
          duration_seconds: params[:duration_seconds],
          status: :issued
        )
        # [DOC-T.127] Відмова валідації — 422 з `errors`, не `create!` → `RecordInvalid` →
        # `rescue_from StandardError` → 500 (відсутня тривалість, тривалість понад ліміт
        # актуатора). Невдалий `save` не комітить, тож `dispatch_to_edge!` не біжить,
        # а кеш ідемпотентності пишеться лише в гілці успіху нижче.
        return render_validation_error(@command) unless @command.save

        # Команда автоматично диспетчеризується через after_commit :dispatch_to_edge!

        respond_to do |format|
          format.json do
            response_body = { command_id: @command.id, status: "accepted" }

            # Механіка відкладеного запису й пастка Rack-арності живуть у
            # `IdempotentRequest` — тут лишається лише ЩО кешуємо.
            remember_idempotent_response!(response_body)

            render json: response_body, status: :accepted
          end
          format.turbo_stream do
            # ⛔ Без `.call`: картка ховає «Аварійну зупинку», коли не має view-контексту
            # (шлях воркерного броадкасту), тож перше ж натискання STOP забирало кнопку.
            # Сам компонент turbo-rails рендерить через `render_in` — із контекстом запиту.
            render turbo_stream: turbo_stream.replace(
              "actuator_#{@actuator.id}",
              Actuators::Card.new(actuator: @actuator, last_command: @command)
            )
          end
          # 🔴 [SEC.25] Гілка ВІДМОВИ вище відповідала браузеру, а гілка УСПІХУ — ні:
          # без JS `button_to` шле звичайний `Accept: text/html`, який не матчив ні
          # json, ні turbo_stream → `UnknownFormat` → `rescue_from StandardError` →
          # 500. Тобто наказ створювався, залізо в лісі рушало, а людина бачила
          # помилку — той самий клас «дія відбулась, і про це не сказано», що й
          # мовчазний 200 (`04_03 §2.2а`), лише голоснішим боком.
          #
          # ⚠️ Категорія `pending`, НЕ `success`: команда тут лише `:issued`, а
          # виконання асинхронне (edge забирає її поллом). `success` стверджував би
          # завершення, якого ще не сталося, — це рівно та хвороба «твердження без
          # доказу», яку ця вісь і лікує. Прецедент — `deployment_dispatched`.
          format.html do
            redirect_to actuator_path(@actuator),
                        status: :see_other,
                        pending: I18n.t("flash.actuators.command_queued")
          end
        end
      end

      # --- СТАТУС КОМАНДИ (Audit Trail) ---
      # GET /actuator_commands/:id
      # Documented as endpoint #49 in 04_03 §4 but was missing from the controller
      # before this fix. The route resolved to NoMethodError at runtime.
      def command_status
        # ⚠️ Порядок гілок НЕ косметика: на `Accept: */*` (дефолт curl і багатьох
        # SDK) Rails віддає ПЕРШИЙ оголошений формат. JSON тут первинний — це
        # документований API-ендпоінт (#49 у `04_03 §4`), і `index`/`show` цього
        # ж контролера теж ведуть з json. Turbo-frame шле явний `Accept: text/html`,
        # тож від порядку не залежить.
        respond_to do |format|
          format.json do
            render json: {
              id: @command.id,
              actuator_id: @command.actuator_id,
              status: @command.status,
              priority: @command.priority,
              command_payload: @command.command_payload,
              duration_seconds: @command.duration_seconds,
              issued_at: @command.created_at,
              sent_at: @command.sent_at,
              executed_at: @command.executed_at,
              error_message: @command.error_message,
              expires_at: @command.expires_at
            }
          end

          # [I18N.2 · клас 2] Turbo-frame тягне СВІЙ фрагмент власним запитом —
          # тобто вже з локаллю глядача (`LocaleSettable` тут відпрацював) і його
          # ж авторизацією (`set_command` org-скоупований). Саме це дозволяє
          # броадкасту не нести жодного перекладеного слова.
          #
          # ⚠️ Фрейм у відповіді — БЕЗ `src`. Не «щоб не було циклу»: Turbo ловить
          # self-referencing src, кидає в консоль `references itself` і лишає фрейм
          # ПОРОЖНІМ — тобто ціна помилки не нескінченний трафік, а назавжди порожня
          # клітинка й тиха помилка, яку ніхто не побачить.
          format.html do
            render Actuators::CommandStatusFrame.new(command: @command), layout: false
          end
        end
      end

      private

      # [ARCH.58] Дім деривації — модель (`ActuatorCommand.override_payload?`),
      # тут лише читання params до створення запису.
      def override_payload?
        ActuatorCommand.override_payload?(params[:action_payload])
      end

      def set_command
        @command = ActuatorCommand.joins(actuator: { gateway: :cluster })
                                  .where(clusters: { organization_id: acting_organization!.id })
                                  .find(params[:id])
      end

      def set_cluster
        @cluster = acting_organization!.clusters.find(params[:cluster_id])
      end

      def set_actuator
        @actuator = Actuator.joins(gateway: :cluster)
                            .where(clusters: { organization_id: acting_organization!.id })
                            .find(params[:id])
      end
    end
  end
end
