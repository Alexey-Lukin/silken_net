# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "eth" # тягне HTTPX: `TRANSPORT_ERRORS` називає його класи під час завантаження

module Web3
  # = ===================================================================
  # 🗣️ ВУЗОЛ ВІДПОВІВ ПРО НАШ ЗАПИТ ⊥ ПРОВАЙДЕР ЗЛАМАВСЯ [ARCH.62, 2026-09-23]
  # = ===================================================================
  # Один дім питання, яке доти ставили ЧОТИРИ місця кожне своїм словником (класифікатор
  # мінту, Celo-сервіс, L1-якір і обидва circuit breaker'и). Ціна розходження виміряна:
  # газ-лімітну родину (нижче) 2026-09-05 вивчив лише класифікатор мінту. Сьогодні
  # читачів два: L1-якір (`Ethereum::StateAnchorService`) читає `first_send_refused?`, `ALREADY_SUBMITTED`,
  # `nonce_spent?` і — гілкою обриву — `Transport`, `ApplicationWeb3Worker` — `Transport` (у
  # `RPC_TRANSIENT_ERRORS` поллера). (Мінт, Celo й обидва breaker'и знято зрізами W5/W1,
  # DOC-T.131; ряд RPC-збоїв, що читав `answered?`, — ⚖️ 2026-12-13, абзац нижче.)
  #
  # Дві множини, і межа між ними — безпека, не стиль:
  #   * `REJECTED` — вузол ВІДКИНУВ кадр на валідації чи виконанні, у мемпул він не
  #     потрапив → безпечно `fail!` і відправити знову. Сюди ж газ-лімітна родина:
  #     Amoy відповідав дослівно `Transaction gas limit is too low, try 74494!`, і поки
  #     вона не мала імені, детермінована відмова ДО броадкасту їхала як ambiguous —
  #     44 мінти в `manual_review` з порожнім хешем (виміряно на canopy 2026-09-05).
  #   * `ALREADY_SUBMITTED` — tx під цим nonce УЖЕ подано (наша попередня чи ця сама),
  #     тож вона могла полетіти → ambiguous, ⛔ ніколи не сліпий re-send (double-spend).
  #   🔴 Межа між ними тримається РІШЕННЯМ, не даними: текст, що збігається з обома
  #   («transaction underpriced» — підрядок «replacement transaction underpriced»),
  #   `rejected?` НЕ є — неоднозначність домінує.
  #
  # ⚠️ `rejected?`/`already_submitted?` судять ТЕКСТ, а не клас, і це несуче: наш
  # власний `Web3::KeySigner::InsufficientGasReserve` (`StandardError`) несе маркер
  # `insufficient funds` саме для того, щоб читатись як вирок ноди — класова перевірка
  # тут зробила б гард виробником `manual_review`-лімбу. ⊕ Якір долю рядка за текстом вирішує лише
  # для `RpcError`; гард він рескʼює за класом (шапка `InsufficientGasReserve`).
  #
  # 🔑 `answered?` — питання писачів метрики RPC-збоїв (ряд знято ⚖️ 2026-12-13 — ⊕ нижче), і воно ВУЖЧЕ: чи НАЙБЛИЖЧА мережева причина в
  # ланцюгу — JSON-RPC-відповідь вузла (`Eth::Client::RpcError`) з однієї з множин.
  # Транспортний збій, піднятий усередині rescue відповіді (його `cause` — та відповідь),
  # лишається збоєм: пошук зупиняється на першому транспорті. Така відповідь доводить,
  # що провайдер ЗДОРОВИЙ — він розібрав наш запит і сказав про нього правду. `RpcError < IOError`, тож без цього предиката кожна з них
  # рахувалась збоєм провайдера, і `sn-alert-rpc-errors` будив би оператора на здоровій
  # інфраструктурі. ⊕ [⚖️ founder 2026-12-13 «Зняти все троє», `06_03 §2.8`] Ряд RPC-збоїв і
  # `sn-alert-rpc-errors` знято, тож продового читача в `answered?` (а з ним і в
  # `already_submitted?`, яку кличе лише він) немає. Предикати лишено свідомо: це дім меж
  # (а)–(д) гочі `web3-pipeline` #41 для першого нового читача — поверненого каскаду чи нової
  # метрики, — а не код, який забули прибрати; вирішувати за ними долю рядка без їхнього
  # спек-покриття не можна.
  # ⚠️ Стеля: множини — ALLOWLIST. JSON-RPC-помилку, якої тут немає («upstream
  # timeout», «header not found», «internal error»), метрика рахувала б збоєм — і
  # це свідомий бік помилки: шлюз, що вже переслав tx, теж відповідає JSON-RPC-помилкою,
  # тож невідоме лишається провайдерським, а не нашим (гоча `web3-pipeline` #40).
  module NodeAnswer
    module_function

    # [ARCH.66] Відмови за ЦІНОЮ: чайова вища за стелю · стеля нижча за base fee · чайова нижча за
    # мінімум вузла · пул повний, а наша ціна найгірша. Тексти — geth (`core/error.go`,
    # `core/txpool/errors.go`) і anvil.
    PRICE_REFUSED = /max priority fee per gas higher|max fee per gas less than|gas price below minimum|transaction underpriced/i

    REJECTED = /revert|insufficient funds|intrinsic gas|gas required exceeds|gas limit is too low|exceeds block gas limit|invalid sender|out of gas|#{PRICE_REFUSED}/i

    # [ARCH.66] Частина `ALREADY_SUBMITTED`, що доводить БЛОК: слот nonce витрачено. Решта тієї
    # множини — tx під ним ще в мемпулі, і наступна з того самого ключа стане в чергу за нею.
    NONCE_SPENT = /nonce too low/i

    # [ARCH.66] Дві половини `ALREADY_SUBMITTED` на першій відправці кажуть протилежне: слот nonce зайнято,
    # у блоці чи в мемпулі, і кадру не взято ⊥ САМЕ ЦЕЙ кадр у вузла вже є.
    SLOT_TAKEN = /#{NONCE_SPENT}|replacement transaction underpriced/i
    FRAME_HELD = /already known|already imported/i

    ALREADY_SUBMITTED = /#{SLOT_TAKEN}|#{FRAME_HELD}/i

    # Найближча причина цього роду — транспорт, не відповідь (`Net::*Timeout < Timeout::Error`,
    # `Errno::* < SystemCallError`; `RpcError < IOError` перевіряється ДО цього переліку).
    # ⊕ [INF.22] Клієнт пулу ходить через HTTPX, а той кладе в `ErrorResponse#error` обидва роди:
    # свої класи (`HTTPX::Error` — обрив фази зʼєднання, DNS, таймаути) і сирі — `Errno::*`
    # (зокрема `ETIMEDOUT`), `SocketError`, `IOError`, TLS і помилки гема http-2
    # (`HTTP2::Error::Error` — h2 HTTPX пропонує за замовчуванням), причому й у фазі зʼєднання,
    # не лише посеред запиту. ⛔ `HTTPX::HTTPError` — ВІДПОВІДЬ зі статусом, не транспорт: її
    # виключає `transport?`, а не цей перелік.
    TRANSPORT_ERRORS = [
      IOError, SocketError, SystemCallError, Timeout::Error,
      OpenSSL::SSL::SSLError, HTTPX::Error, HTTP2::Error::Error
    ].freeze

    def rejected?(error)
      text = error.message.to_s
      REJECTED.match?(text) && !ALREADY_SUBMITTED.match?(text)
    end

    # Відповідь на ПЕРШУ відправку кадру: вузол його не взяв. ⛔ Лише на першу: на повторі слот тримає,
    # можливо, наша ж попередня tx. `FRAME_HELD` домінує: шлюз над кількома вузлами зліплює їхні
    # відповіді, і одного «already known» досить — кадр полетів. ⚠️ Стеля: шлюз, що переслав кадр двічі,
    # відповідає лише про другу відправку (`05_04 §5`).
    def first_send_refused?(error)
      text = error.message.to_s
      (REJECTED.match?(text) || SLOT_TAKEN.match?(text)) && !FRAME_HELD.match?(text)
    end

    def already_submitted?(error)
      ALREADY_SUBMITTED.match?(error.message.to_s)
    end

    def nonce_spent?(error)
      NONCE_SPENT.match?(error.message.to_s)
    end

    def answered?(error)
      rpc = rpc_error_in(error)
      !rpc.nil? && (rejected?(rpc) || already_submitted?(rpc))
    end

    def rpc_error_in(error)
      return nil if error.nil?
      return error if error.is_a?(Eth::Client::RpcError)
      return nil if transport?(error)

      rpc_error_in(error.cause)
    end

    # Чи сам виняток — збій транспорту (провайдер не дав відповіді), а не відповідь вузла.
    # Читають гілка обриву L1-якоря, пошук відповіді в ланцюгу `cause` вище і фінальна перевірка
    # поллера — та поруч із цим матчером тримає ще й власний перелік (`RPC_TRANSIENT_ERRORS`,
    # чий `IOError` пускає й `RpcError` — для неї обидва ведуть у `:manual_review`).
    def transport?(error)
      return false if error.is_a?(Eth::Client::RpcError) || error.is_a?(HTTPX::HTTPError)

      TRANSPORT_ERRORS.any? { |klass| error.is_a?(klass) }
    end

    # Матчер для `rescue`: `rescue Web3::NodeAnswer::Transport => e` ловить рівно те, що
    # `transport?`, — щоб гілка обриву не тримала власного переліку класів поруч із цим домом.
    module Transport
      def self.===(error) = Web3::NodeAnswer.transport?(error)
    end
  end
end
