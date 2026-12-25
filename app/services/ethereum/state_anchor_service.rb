# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "eth"
require "digest"
require "zlib"

module Ethereum
  # =========================================================================
  # ⚓ STATE ROOT ANCHORING SERVICE (L1 Ethereum Mainnet)
  # =========================================================================
  # Реалізує архітектуру "State Root Anchoring" (Rollup-стиль):
  # один раз на тиждень криптографічний хеш усього стану SilkenNet
  # записується у смарт-контракт на Ethereum Mainnet (32 байти).
  #
  # Це фінальна печатка, яка доводить усьому світу:
  # "Те, що сталося в SilkenNet до цього моменту, є істиною,
  #  і її більше ніколи не можна змінити."
  #
  # Gas-ефективність: тільки 1 запис (bytes32) на тиждень.
  #
  # [BLOCKER-2] Зберігає state_root та tx_hash в EthereumAnchor для аудит-трейлу.
  # [BLOCKER-3] Gas management: max_fee_per_gas + gas_limit safety caps.
  # [BLOCKER-4] Inline ETH balance guard перед відправленням транзакції.
  # [BLOCKER-6] Зберігає компоненти state_root для незалежної верифікації.
  # =========================================================================
  class StateAnchorService
    # ABI для контракту StateRootAnchor на Ethereum Mainnet
    ANCHOR_ABI = [
      {
        "inputs" => [
          { "internalType" => "bytes32", "name" => "root", "type" => "bytes32" }
        ],
        "name" => "storeStateRoot",
        "outputs" => [],
        "stateMutability" => "nonpayable",
        "type" => "function"
      },
      {
        "inputs" => [],
        "name" => "lastAnchorTime",
        "outputs" => [ { "internalType" => "uint256", "name" => "", "type" => "uint256" } ],
        "stateMutability" => "view",
        "type" => "function"
      }
    ].to_json

    # [BLOCKER-3] Ліміт газу `storeStateRoot` — за ПЕРШИМ записом: він пише шість нових слотів, і
    # доки не ліг, кожна спроба знову перша.
    # 🔴 [ARCH.66, 2026-12-24] Доти стояло 100 000 на здогаді «1 SSTORE + event ≈ 45k» — обидва
    # перші якорі canopy відкотились `out of gas` рівно на ліміті. Виміряно `eth_estimateGas`:
    # 687 620 на Sepolia (Glamsterdam, EIP-8037: новий слот ≈ 110k), 160 443 за чинними правилами
    # mainnet, які та сама вилка замінить; усі числа — `05_04 §4`. Зайвий ліміт газу не коштує, але
    # гаманець мусить тримати резерв `ліміт × ETHEREUM_MAX_FEE_GWEI`
    # (`Web3::KeySigner#assert_gas_reserve!`).
    DEFAULT_GAS_LIMIT = 900_000

    # ⊕ [ARCH.62] Константи fee (100 Gwei cap / 2 Gwei tip) переїхали у
    # `Web3::FeePolicy` разом із присвоєнням — тримати їх тут означало б другий
    # дім для тих самих чисел. Імена ENV не змінились.

    # [BLOCKER-4] Мінімальний баланс ETH на oracle-гаманці для виконання L1 транзакції.
    # 0.01 ETH — операторська шкала витрати (ціна кількох якорів), а не резерв однієї транзакції:
    # той залежить від ліміту й стелі fee, і його судить `Web3::KeySigner#assert_gas_reserve!`.
    # [INF.22] Default value — fallback if SystemParameter not seeded yet.
    DEFAULT_MIN_ANCHOR_BALANCE_ETH = 0.01

    # One-Home порога газу гаманця якоря: гард перед відправкою нижче, `EthereumAnchorSamplerWorker` і
    # зонд `treasury:balances` читають одне число, а не кожен свій дефолт.
    # Рядок, який консольний `set` створив без `value_type`, приходить текстом, і модель його не судить. ⛔ Не `.to_f`:
    # нуль замість нечитабельного порога закрив би тривогу про газ як «відновлено» і зняв гард перед відправкою.
    def self.min_balance_wei
      raw = SystemParameter.current(:oracle_min_balance_eth, default: DEFAULT_MIN_ANCHOR_BALANCE_ETH)
      ((Float(raw, exception: false) || DEFAULT_MIN_ANCHOR_BALANCE_ETH) * (10**18)).to_i
    end

    # [ARCH.66 companion] Node-помилки, що доводять: tx під нашим nonce уже досяг мережі (mined
    # або мемпул), тож same-nonce re-broadcast відхилено. На resume (`:pending` з персистованим
    # nonce) → перший broadcast landed, tx_hash втрачено у crash → escalate людині, не blind-retry.
    # Дім множини — `Web3::NodeAnswer::ALREADY_SUBMITTED` [ARCH.62], спільний із money-path.
    AMBIGUOUS_ALREADY_LANDED = Web3::NodeAnswer::ALREADY_SUBMITTED

    # [ARCH.12] Верхня межа вікна = now − GRACE: рядок телеметрії, що комітиться ПІД ЧАС
    # repeatable_read-снапшота (created_at уже поставлено, commit ще ні), інакше випав би
    # з ЦЬОГО вікна назавжди (наступне стартує вище). GRACE >> insert-латентності; residual
    # (commit довший за GRACE) — теоретичний, задокументовано в 05_04. Історичні вікна
    # НЕ залежать від значення — обидві межі персистуються. One-Home значення = Mrv.
    WINDOW_GRACE = Mrv::WINDOW_GRACE

    # [ARCH.66] Запас понад 6 діб контракту для відкладеної спроби: час блоку розходиться з нашим до ≈ 12 с, а
    # спроба на секунду раніше коштує газу цілого відкоту.
    ANCHOR_INTERVAL_MARGIN = 10.minutes

    # [ARCH.66] Ключ сесійного advisory-лока ПРОГОНУ якоря. Без нього guard `in_flight` читає без
    # локу, і два одночасні прогони створюють два `:pending` з різними коренями: ручний enqueue
    # поверх крона (concurrency 15 — потоки одного процесу) або джоб вмираючого прогону, який
    # Sidekiq на жорсткому вимкненні повертає в Redis ДО того, як вбити потік, а у вікні
    # rolling-деплою підхоплює новий контейнер. Сусідні nonce: другий корінь ревертить
    # `MIN_ANCHOR_INTERVAL` контракту — газ і `:failed`. (Той самий nonce обійшовся б без цього: програвший
    # дістає відмову на першій відправці, `:failed`, і ретрай знаходить рядок переможця.) Подвійного
    # спрацювання КРОНА немає: sidekiq-scheduler реєструє кожен тік у Redis один раз на всі процеси — це
    # про тіки, не про дублі джоба.
    # Сесійний, не транзакційний: намір мусить закомітитись ДО broadcast (гоча web3 #10), а
    # `generate_state_root` відкриває власну REPEATABLE READ транзакцію. TTL немає — лок живе, доки
    # жива сесія-власник (`SessionAdvisoryLock`, там і обидві його діри).
    RUN_LOCK_KEY = Zlib.crc32("silkennet:ethereum_anchor:run")

    # [ARCH.66] Лок зайнятий — КИДАЄМО, а не поступаємося мовчки: власником буває й вмираючий
    # прогін (вище), і `nil` Sidekiq записав би як успіх — тиждень без якоря. Ретрай (~15 с)
    # знайде лок вільним, а guard `in_flight` відновить чи пропустить; вичерпані ретраї — dead set.
    class RunInProgress < StandardError; end

    # Генерує State Root. leaf0 = SHA256 агрегат-рядка з трьох полів:
    # 1. Кількість активних дерев — [E.54] метрика покриття: різка зміна без записів монтажу,
    #    демонтажу чи смерті вказує на маніпуляцію або системну помилку
    # 2. Корінь голів усіх ланцюгів AuditLog — [ARCH.122]
    # 3. Поточний timestamp (UTC)
    # [DOC-T.131] Грошових сум у leaf0 немає: якір свідчить про дерева, не про емісію.
    #
    # [BLOCKER-6] Повертає Hash з усіма компонентами для збереження в EthereumAnchor.
    #
    # [SNAPSHOT ISOLATION]: усе читається в транзакції REPEATABLE READ — лічильник дерев,
    # голови ланцюгів і телеметрія-листя бачать один «заморожений» знімок БД, навіть якщо
    # паралельний воркер (AuditLogWorker, інтейк) пише між запитами.
    # [ARCH.12 Фаза 1а] state_root = Merkle-корінь: tier2-листя = [leaf0-агрегат] + cluster-субкорені.
    # leaf0 = SHA256 агрегат-формули (EthereumAnchor.aggregate_payload — One-Home з verify), тож
    # незалежна верифікація зі збережених колонок живе далі; per-record телеметрія-листя
    # (Mrv::TelemetryLeaf) дають inclusion-proof для lineage-бандла.
    def generate_state_root
      ActiveRecord::Base.transaction(isolation: :repeatable_read) do
        active_tree_count = Tree.active.count
        # [ARCH.122, ⚖️ founder 2026-10-24] Корінь голів УСІХ ланцюгів, не голова глобально
        # останнього рядка (та запечатувала ланцюг лише організації, що писала останньою).
        chain_heads = AuditLog.chain_heads
        latest_chain_hash = EthereumAnchor.chain_heads_root(chain_heads)
        timestamp = Time.current.utc

        leaf0 = Digest::SHA256.hexdigest(
          EthereumAnchor.aggregate_payload(
            active_tree_count: active_tree_count, chain_hash: latest_chain_hash, anchored_at: timestamp
          )
        )

        # Вікно ланцюжиться від window_to ПОПЕРЕДНЬОГО confirmed merkle-якоря (перший → from-genesis);
        # (from, to] — суміжні вікна не перетинаються і не лишають дір.
        window_from = EthereumAnchor.status_confirmed.where(root_version: 1)
                                    .order(anchored_at: :desc, id: :desc).pick(:window_to)
        window_to = timestamp - WINDOW_GRACE
        subroots, leaf_count = telemetry_subtree_roots(window_from, window_to)

        tier2 = [ { "kind" => "aggregate", "root" => leaf0, "chain_heads" => chain_heads } ] + subroots
        state_root = MerkleTree.root(tier2.map { |entry| entry["root"] })

        {
          state_root: state_root,
          active_tree_count: active_tree_count,
          chain_hash: latest_chain_hash,
          anchored_at: timestamp,
          window_from: window_from,
          window_to: window_to,
          leaf_count: leaf_count,
          subtree_roots: tier2,
          root_version: 1
        }
      end
    end

    # Записує State Root у смарт-контракт на Ethereum Mainnet (L1).
    # [BLOCKER-2] Зберігає результат в EthereumAnchor для аудит-трейлу.
    # [BLOCKER-3] Використовує gas safety caps.
    # [BLOCKER-4] Перевіряє баланс ETH перед відправленням.
    # [DOUBLE-ANCHOR GUARD] Перевіряє наявність in-flight anchor перед створенням нового —
    # під локом прогону [ARCH.66], тож перевірка, запис наміру й broadcast належать одному прогону.
    #
    # @return [EthereumAnchor, nil] Збережений запис з tx_hash та state_root; nil — контракт нового кореня ще не
    #   прийме (`defer_until_accepted`).
    # @raise [RunInProgress] лок прогону тримає інша сесія — нічого не записано, повторить ретрай.
    def anchor_to_l1!
      busy = RunInProgress.new("Лок прогону якоря тримає інша сесія (живий чи вмираючий прогін) — " \
                               "нічого не записано, ретрай Sidekiq повторить спробу.")
      SessionAdvisoryLock.hold(RUN_LOCK_KEY, busy: busy) { |lock| anchor_under_run_lock!(lock) }
    end

    private

    def anchor_under_run_lock!(lock)
      # [DOUBLE-ANCHOR GUARD] Незакінчений anchor (`in_flight`; хто до нього належить — у моделі)
      # означає, що попередня TX може бути в мемпулі Ethereum. Створення нового state_root
      # призведе до подвійного якорення (два state_root за один тиждень на L1).
      # Замість цього пробуємо дослати існуючий anchor.
      existing_anchor = EthereumAnchor.in_flight.order(created_at: :desc).first

      if existing_anchor&.status_sent?
        # TX вже відправлена і може бути в мемпулі — не відправляємо дублікат.
        # [ARCH.66] Re-arm поллер: якщо його попередній enqueue загубився (Redis-мигання на
        # perform_in) або той поллер помер, weekly-resume дає швидше відновлення за 6-год
        # sweeper-backstop. Дубль безпечний (confirm! with_lock + status_sent? = idempotent).
        EthereumAnchorConfirmationWorker.perform_async(existing_anchor.id)
        Rails.logger.info "⚓ [Ethereum L1] In-flight anchor detected (status: sent, " \
                          "tx_hash: #{existing_anchor.tx_hash}). Skipping to avoid double-anchoring."
        return existing_anchor
      end

      if existing_anchor&.status_pending?
        # Anchor створено, але TX не відправлена (crash між create! і transact).
        # Перевикористовуємо цей anchor замість генерації нового state_root.
        anchor = existing_anchor
        state_root = anchor.state_root
        Rails.logger.info "⚓ [Ethereum L1] Resuming pending anchor (state_root: #{state_root[0..15]}...)."
      else
        last_sealed_at = last_anchor_on_chain
        return defer_until_accepted(last_sealed_at) if last_sealed_at > EthereumAnchor::MIN_ANCHOR_INTERVAL.ago

        report_broken_audit_chains
        root_data = generate_state_root
        state_root = root_data[:state_root]
        lock.verify!

        # [BLOCKER-2] Створюємо запис до відправлення TX для crash recovery.
        # Послідовний перезапуск ловить in_flight-guard вище, паралельний сюди не доходить — його
        # зупиняє лок прогону в `anchor_to_l1!` (RUN_LOCK_KEY) — іншої дедуплікації немає.
        anchor = EthereumAnchor.create!(
          state_root: state_root,
          active_tree_count: root_data[:active_tree_count],
          chain_hash: root_data[:chain_hash],
          anchored_at: root_data[:anchored_at],
          window_from: root_data[:window_from],
          window_to: root_data[:window_to],
          leaf_count: root_data[:leaf_count],
          subtree_roots: root_data[:subtree_roots],
          root_version: root_data[:root_version],
          status: :pending
        )
      end

      client = Web3::RpcConnectionPool.client_for("ALCHEMY_ETHEREUM_RPC_URL")
      # Деривація — через `Web3::OracleSigner` (роль `:anchor`, бекенд `LocalEnvSigner`
      # над deploy-ENV). [SEC.17] архівовано зрізом W1: KMS-бекенд шва ніс лише мінтера.
      signer = Web3::OracleSigner.for(:anchor)

      # [BLOCKER-4] Inline guard clause — перевірка балансу ETH перед відправленням.
      # [INF.22] Threshold configurable через SystemParameter (адмін-параметр, 24h cache).
      min_balance_wei = self.class.min_balance_wei
      balance = client.get_balance(signer.address)
      # 🔴 [ВИМІРЯНО 2026-09-06] НУЛЬ ≠ ВИЧЕРПАННЯ — четверта нога вже ратифікованого
      # присуду. 09-05 цей розкол відвантажили на Polygon, Celo й Solana, а L1-якір
      # свіп не дістав, тож ЄДИНА гілка тут стверджувала ВИТРАТУ («Insufficient»)
      # там, де адресу просто не поповнювали, і посилала оператора шукати витік,
      # якого не існує. Знайшов не аудит форми, а перелік того, ХТО ЩЕ належить до
      # класу ([`00_05 §3`](00_05_AI_Native_Operating_Model): ратифікувавши фікс,
      # свіпай не «де я його застосував», а «хто робить інакше»).
      # ⚠️ Тут це дорожче, ніж у сусідів: рядок ще й ПЕРСИСТИТЬСЯ в
      # `anchor.error_message`, тобто хибний діагноз переживає інцидент і читається
      # пізніше як факт.
      # 🔴 [ARCH.66, 2026-12-24] `:failed` — лише рядку, чий broadcast ще не починався. Персистований
      # `nonce` означає, що транзакція могла лягти й сама опустити баланс: `:failed` без tx_hash
      # вивів би такий рядок і з `in_flight` (далі — другий корінь), і з гардованих переходів моделі.
      # Йому гард лише кидає; рядок лишається `:pending`. Те саме правило — на гардах підписанта
      # (`rescue` нижче).
      never_broadcast = anchor.nonce.nil?
      if balance.zero?
        anchor.update!(status: :failed, error_message: "Anchor wallet NOT PROVISIONED: balance is exactly 0") if never_broadcast
        raise "🚨 [Ethereum L1] Якір НЕ ПРОВІЖИНЕНО: баланс рівно 0 — стан НАЛАШТУВАННЯ, не вичерпання. " \
              "⛔ Не шукати витік: звір `nonce` (0 = з адреси не йшло нічого)."
      elsif balance < min_balance_wei
        anchor.update!(status: :failed, error_message: "Insufficient ETH balance: #{balance}") if never_broadcast
        raise "🚨 [Ethereum L1] Баланс якоря НИЖЧИЙ ЗА МІНІМУМ: #{balance} wei " \
              "(поріг #{min_balance_wei} wei) — витрачено більше, ніж поповнено."
      end

      # Конвертуємо SHA256 hex string → bytes32 для EVM
      root_bytes = "0x#{state_root}"

      # [BLOCKER-3] Gas management: явні ліміти та fee caps
      gas_limit = ENV.fetch("ETHEREUM_GAS_LIMIT", DEFAULT_GAS_LIMIT).to_i

      # [ARCH.66 companion — F2a double-send guard] Персистимо nonce ПЕРЕД broadcast. Crash між
      # transact() і update!(:sent) лишає anchor :pending з уже-персистованим nonce → resume-гілка
      # (нижче, existing_anchor&.status_pending?) ре-використає ТОЙ САМИЙ слот. Без цього resume
      # кликав би авто-nonce: pending-count уже врахував завислий tx → nonce+1 = ДРУГИЙ незалежний
      # on-chain запис (обидва майнились би; контракт revert'нув би дубль, але спалений gas +
      # брехливий :failed). Новий anchor → get_nonce (pending-tag) + persist; resume → nonce уже є,
      # get_nonce НЕ кликається → same-nonce re-broadcast (node: replace / already-known / nonce-too-low).
      lock.verify!
      anchor.update!(nonce: client.get_nonce(signer.address)) if anchor.nonce.nil?

      # 🔴 [SEC.17] FEE ЇДЕ АТРИБУТАМИ КЛІЄНТА, НЕ KWARG'АМИ — і це не стиль.
      # `Eth::Client#transact` (eth 0.5.17 `client.rb:322-336`) читає рівно
      # `tx_value/gas_limit/address/legacy/sender_key/nonce`; обидва fee-kwarg'и
      # він ІГНОРУЄ й бере значення з атрибутів клієнта. Доти ми їх сумлінно
      # рахували з ENV і передавали в порожнечу, тобто на дроті стояли gem-дефолти
      # `Tx::DEFAULT_GAS_PRICE` = 42.69 Gwei / `DEFAULT_PRIORITY_FEE` = 1.01 Gwei —
      # НИЖЧЕ за наші 100/2. Наслідок операційний, а не косметичний: на завантаженому
      # L1 (base fee > 42.69) якір не майниться взагалі й осідає в `:sent`-лімбі, а
      # `ETHEREUM_MAX_FEE_GWEI` — важіль, яким рунбук велить його розчистити, — не
      # робив НІЧОГО.
      # ⊕ [ARCH.62, 2026-08-28] Fee більше НЕ присвоюється тут — і зникла разом із
      # присвоєнням причина, чому воно стояло впритул до `transact`. Політика живе
      # у `Web3::FeePolicy` і накладається на МІСЦІ НАРОДЖЕННЯ клієнта
      # (`Web3::RpcConnectionPool#build_client`), тобто ДО того, як його візьме
      # будь-який споживач, а з 2026-09-11 ще й ПЕРЕД КОЖНИМ ПІДПИСОМ
      # (`Web3::KeySigner#transact` → `refresh_fee!`). ⊕ Для L1 це не змінює
      # нічого й не змінить: `ETHEREUM_*_FEE_GWEI` мають дефолти в самому
      # `ENV.fetch`, тож якір завжди на ЗАПІНЕНІЙ гілці — обидва накладання
      # приносять ті самі 100/2 Gwei, виміру він не дістає, зайвого RPC не
      # платить, і це доводить пін `.twice` у власній спеці сервісу.
      # Цей сервіс перестав бути єдиним місцем у дереві, де
      # fee взагалі існує, і став одним зі споживачів спільного дому — числа для
      # chain 1 там ті самі (`ETHEREUM_MAX_FEE_GWEI`/`ETHEREUM_PRIORITY_FEE_GWEI`,
      # дефолти 100/2), тож поведінка L1 не змінилась. Абзац вище лишається як
      # ІСТОРІЯ дефекту: він пояснює, ЧОМУ kwarg'и були оголошенням без механізму.
      # `gas_limit` лишається ТУТ свідомо — він властивість ЦЬОГО виклику
      # (`DEFAULT_GAS_LIMIT`), а не мережі.

      tx_hash = signer.transact(
        client, anchor_contract, "storeStateRoot", root_bytes,
        nonce: anchor.nonce,
        legacy: false,
        gas_limit: gas_limit
      )

      # [BLOCKER-2] Оновлюємо запис з tx_hash
      anchor.update!(status: :sent, tx_hash: tx_hash)

      # [ARCH.66] Довершуємо lifecycle: поллер receipt'а → :confirmed/:failed/:manual_review.
      # Без цього anchor вічно :sent (fire-and-forget) → double-anchor guard деградує до
      # голого таймера. perform_in(30s) — receipt рідко готовий миттєво (дзеркало money-path).
      EthereumAnchorConfirmationWorker.perform_in(30.seconds, anchor.id)

      Rails.logger.info "⚓ [Ethereum L1] State Root anchored: #{state_root} → TX: #{tx_hash}"

      anchor
    rescue Web3::KeySigner::InsufficientGasReserve, Web3::KeySigner::NonPositiveFeeCap, Eth::Tx::ParameterError => e
      # 🔴 [ARCH.66, 2026-12-24] Ці відмови — ДО підпису (`ParameterError` — гем не збирає транзакції:
      # `ETHEREUM_GAS_LIMIT=900k` читається як 900), а `nonce` у рядку вже є. Рядкові, якому
      # його дав цей самий прогін, — `:failed`, як і на гарді балансу: доти він читався «міг
      # полетіти», і після тижнів без резерву першим на L1 ліг би стан найпершого понеділка.
      anchor.update!(status: :failed, error_message: e.message.truncate(450)) if never_broadcast
      raise
    rescue Net::OpenTimeout, Net::ReadTimeout, HTTPX::TimeoutError => e
      # [INF.22] HTTPX — транспорт клієнта пулу; його помилки доходять сюди класом лише після
      # `Web3::RpcConnectionPool::TransportErrors` (доти гем ховав їх у `NoMethodError`).
      # [S6.7 DOUBLE-ANCHOR GUARD]: Do NOT mark as :failed on network timeout.
      # The TX may already be in the Ethereum mempool — marking :failed would cause
      # the retry to create a NEW state_root, risking double-anchoring on L1.
      # Keeping status :pending lets the in_flight guard resume this anchor on retry.
      # Note: error_message truncated to 450 chars to leave room for the ~50-char prefix.
      if anchor&.persisted?
        anchor.update!(error_message: "Timeout (TX may be in-flight): #{e.message.truncate(450)}")
        Rails.logger.warn "⚠️ [Ethereum L1] Timeout — anchor #{anchor.id} kept as :pending " \
                          "(TX may be in mempool). Next retry will resume. Error: #{e.message}"
      end
      raise "Ethereum L1 Timeout: #{e.message}"
    rescue Eth::Client::RpcError => e
      # [ARCH.66 companion] RpcError < IOError → МУСИТЬ бути перед `rescue IOError` нижче. На resume
      # (`:pending` з персистованим nonce) node-відмова `nonce too low`/`already known` доводить, що
      # перший broadcast під цим nonce уже досяг мережі до crash (tx_hash втрачено у вікні) — N+1
      # неможливий (той самий слот), тож escalate людині замість осідання у `:pending`-limbo (що
      # rescue IOError нижче й робив би). Невідома відповідь → raise, рядок лишається `:pending`.
      # ⊕ [ARCH.66] На ПЕРШІЙ відправці рядка відмова вузла — те саме, що гард підписанта вище: кадру не взято,
      # тож `:failed`, і ретрай печатає поточний стан зі свіжим nonce. Сюди ж «nonce too low»: вузол віддав
      # застарілий nonce, і слот уже чужий. ⚠️ Стеля: відповідь каже про ОСТАННЮ відправку, а шлюз міг переслати
      # кадр двічі. Перша вже в блоці — geth каже «nonce too low» про нашу ж tx, і `:failed` дістає рядок, чий
      # корінь на L1. Другого кореня контракт не прийме; чи ліг цей, скаже `rootTimestamps`, і рядок посилає туди сам.
      if never_broadcast && Web3::NodeAnswer.first_send_refused?(e)
        anchor.update!(status: :failed, error_message: "Вузол не взяв першої відправки (nonce #{anchor.nonce}): " \
                                                       "#{e.message.truncate(200)}. Якщо rootTimestamps(0x#{anchor.state_root}) " \
                                                       "контракту ≠ 0, корінь усе ж ліг.")
      elsif anchor&.persisted? && anchor.status_pending? && ambiguous_already_landed?(e.message)
        # [ARCH.66] Звірка людини — за КОРЕНЕМ, не лише за адресою+nonce: під тим самим nonce може
        # лежати чужий запис того ж ключа (ручний `cast send`), і `confirm!` кореня не перевіряє.
        # Корінь — ПЕРЕД відповіддю ноди: `truncate(450)` зрізає хвіст, і першою має йти вона.
        anchor.escalate_pending_ambiguous!(
          "Resume re-broadcast rejected: під nonce #{anchor.nonce} уже є tx, tx_hash втрачено. Etherscan: " \
          "адреса #{signer.address}, nonce #{anchor.nonce}; input мусить нести 0x#{anchor.state_root} — " \
          "збіг → вписати tx_hash і confirm!, інший корінь → mark_failed!. Нода: #{e.message.truncate(100)}"
        )
        Rails.logger.warn "⚓ [ARCH.66] Resume ambiguous ##{anchor.id} (nonce #{anchor.nonce} spent) → " \
                          ":manual_review (tx_hash lost, оператор звіряє etherscan)."
        # 🔴 [ARCH.66, 2026-12-24] Рядок минулого понеділка вийшов з `in_flight`, а його tx уже в блоці —
        # контракт прийме новий корінь, тож той самий прогін печатає ЦЕЙ тиждень. Доти джоба
        # закінчувалась тут зеленою, не пославши нічого. ⛔ Лише `nonce_spent?`: доки стара в мемпулі,
        # новий корінь стане за нею й відкотиться (`MIN_ANCHOR_INTERVAL` рахує від неї). Коли саме вона
        # лягла, скаже `lastAnchorTime`: менш ніж 6 діб тому — корінь цього тижня відкладеться.
        return anchor unless Web3::NodeAnswer.nonce_spent?(e) &&
                             anchor.created_at <= EthereumAnchor::MIN_ANCHOR_INTERVAL.ago

        return anchor_under_run_lock!(lock)
      end
      raise "Ethereum L1 RPC Error: #{e.message}"
    rescue Web3::NodeAnswer::Transport => e
      # [INF.22] Транспорт судить дім питання — `Web3::NodeAnswer.transport?`: `IOError`, сирі
      # `Errno::*`/`SocketError`/TLS/http-2, які віддає HTTPX, і його власні класи (DNS, обрив
      # фази зʼєднання); `RpcError` (< IOError) забирає гілка вище, таймаути Net і HTTPX — ще
      # вище (сирий `Errno::ETIMEDOUT` чи `Timeout::Error` ловить ця гілка — стан той самий,
      # лише повідомлення «Connection error»), а `HTTPX::HTTPError` транспортом не є.
      # [S6.7 DOUBLE-ANCHOR GUARD]: Same rationale as timeout — connection reset
      # after transact() means TX may have been broadcast before the socket closed.
      # Note: error_message truncated to 450 chars to leave room for the ~50-char prefix.
      if anchor&.persisted?
        anchor.update!(error_message: "Connection error (TX may be in-flight): #{e.message.truncate(450)}")
        Rails.logger.warn "⚠️ [Ethereum L1] Connection error — anchor #{anchor.id} kept as :pending " \
                          "(TX may be in mempool). Next retry will resume. Error: #{e.message}"
      end
      raise "Ethereum L1 Connection Error: #{e.message}"
    end

    # [ARCH.66] Голови ланцюгів `generate_state_root` читає, не перераховуючи, тож без цієї звірки
    # порваний журнал ліг би в L1 як справний. Печатки розрив НЕ спиняє: один зіпсований рядок не сміє
    # позбавити її всю телеметрію, — а каже про нього Sentry. Відмова самої звірки печатки теж не коштує.
    # 🔴 Голови — УСІХ підтверджених якорів, не останнього: підроблену наступна печатка взяла б за нову
    # базу, і вже за тиждень звірка мовчала б. А самі голови лежать у тій самій базі, тож спершу їх судить корінь їхнього
    # якоря (він — в L1): переписані разом із журналом, вони перестають його давати.
    # Ланцюг і лічба — у `fingerprint`: події з одного місця коду Sentry зводить за стеком, не за текстом, і новий розрив
    # заходив би мовчки у старе, вже заглушене повідомлення.
    def report_broken_audit_chains
      confirmed = EthereumAnchor.status_confirmed.where(root_version: 1).order(:id).to_a
      confirmed.reject(&:verify_state_root).each do |anchor|
        Rails.logger.error "🛑 [ARCH.66] Складові якоря ##{anchor.id} не дають його кореня. Печатка йде далі."
        Sentry.capture_message("Якір ##{anchor.id} не збігається зі своїми складовими", level: :error,
                               fingerprint: [ "anchor-components", anchor.id.to_s ])
      end
      sealed = confirmed.flat_map { |anchor| Array(anchor.subtree_roots).first.to_h["chain_heads"] || [] }.uniq

      AuditLog.broken_chains(sealed_heads: sealed).each do |chain|
        message = "Журнал аудиту порвано: #{chain[:organization_id] ? "організація #{chain[:organization_id]}" : "системний ланцюг"}, " \
                  "рядки #{chain[:rows].join(", ").presence || "—"} (усього #{chain[:rows_total]}), " \
                  "запечатаних голів, яких у журналі вже немає, — #{chain[:lost_heads]}"
        Rails.logger.error "🛑 [ARCH.66] #{message}. Печатка йде далі."
        Sentry.capture_message(message, level: :error,
                               fingerprint: [ "audit-chain", *chain.values_at(:organization_id, :rows_total, :lost_heads) ].map(&:to_s))
      end
    rescue ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionFailed
      raise # лок прогону жив у тому зʼєднанні: далі йти без нього не можна
    rescue StandardError => e
      Rails.logger.error "🛑 [ARCH.66] Журнал аудиту не звірено: #{e.class}"
      Sentry.capture_message("Журнал аудиту не звірено (#{e.class})", level: :error)
    end

    # [ARCH.66] Коли контракт востаннє прийняв корінь. Лише з ланцюга: база миті майнінгу не зберігає, а рядок із
    # `:manual_review` міг лягти будь-коли. Збій читання — звичайний ретрай, рядка ще немає.
    def last_anchor_on_chain
      seconds = Web3::RpcConnectionPool.client_for("ALCHEMY_ETHEREUM_RPC_URL").call(anchor_contract, "lastAnchorTime")
      # Порожня відповідь — коду за адресою немає; нуль замість неї читався б «ще не якорились», і корінь пішов би
      # транзакцією в порожнечу, яку вузол підтвердив би успіхом.
      raise "🚨 [Ethereum L1] За адресою ETHEREUM_ANCHOR_CONTRACT контракту немає: lastAnchorTime без відповіді." if seconds.nil?

      Time.zone.at(seconds)
    end

    # [ARCH.66] Попередня печатка лягла менш ніж 6 діб тому (газ, поповнення посеред тижня, gas-bump оператора): новий
    # корінь відкотився б — газ, `:failed` і тиждень без печатки, бо джоба на `:sent` уже зелена. Тож ні рядка, ні
    # транзакції, а спроба — на мить, коли контракт прийме. На понеділок розклад вертається сам, на добу за тиждень
    # (після четверга — за чотири печатки, після неділі — за сім); зсунутий лише день: печатку має кожен тиждень.
    # Якщо ж на L1 уже печатка ЦЬОГО тижня (повторний ручний запуск), наступну зробить крон: спроба «за 6 діб»
    # печатала б у неділю, і кожен понеділок зсував би розклад ще на добу назад.
    def defer_until_accepted(last_sealed_at)
      if last_sealed_at >= Time.current.utc.beginning_of_week
        Rails.logger.warn "⚓ [Ethereum L1] Печатка цього тижня вже на L1 (#{last_sealed_at.iso8601}) — нового кореня не шлемо."
      else
        accepted_at = last_sealed_at + EthereumAnchor::MIN_ANCHOR_INTERVAL + ANCHOR_INTERVAL_MARGIN
        EthereumAnchorWorker.perform_at(accepted_at)
        Rails.logger.warn "⚓ [Ethereum L1] Попередня печатка лягла #{last_sealed_at.iso8601}, менш ніж 6 діб тому, — " \
                          "корінь цього тижня відкладено до #{accepted_at.iso8601}."
      end
      nil
    end

    def anchor_contract
      Eth::Contract.from_abi(name: "StateRootAnchor", address: ENV.fetch("ETHEREUM_ANCHOR_CONTRACT"), abi: ANCHOR_ABI)
    end

    # [ARCH.12] Cluster-субкорені вікна (from, to]: детермінований порядок = cluster_id asc,
    # NULL-cluster sentinel-групою останньою; листя всередині кластера — (created_at, id) asc.
    # [transitional] один процес вантажить усе тижневе вікно в память (partition-scan hot-path;
    # стеля ~10^6 листя) — upgrade-path = per-cluster субкорінь-воркери поверх збережених
    # subtree_roots → ARCH.52. Ієрархія тут форму дає, масштаб ще ні (05_04).
    def telemetry_subtree_roots(window_from, window_to)
      base = TelemetryLog.joins(:tree).where(created_at: ..window_to)
      base = base.where("telemetry_logs.created_at > ?", window_from) if window_from

      cluster_ids = base.distinct.pluck("trees.cluster_id")
                        .sort_by { |cid| cid.nil? ? [ 1, 0 ] : [ 0, cid ] }
      leaf_count = 0

      subroots = cluster_ids.map do |cid|
        leaf_cids = base.where(trees: { cluster_id: cid })
                        .order(:created_at, :id)
                        .preload(:tree)
                        .map { |log| Mrv::TelemetryLeaf.cid_for(log) }
        leaf_count += leaf_cids.size
        { "cluster_id" => cid, "root" => MerkleTree.root(leaf_cids) }
      end

      [ subroots, leaf_count ]
    end

    # [ARCH.66 companion] Чи node-помилка = «tx під цим nonce уже досяг мережі» (див. AMBIGUOUS_ALREADY_LANDED).
    def ambiguous_already_landed?(message)
      AMBIGUOUS_ALREADY_LANDED.match?(message.to_s)
    end
  end
end
