# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "bigdecimal"

# = ===================================================================
# 📏 ETHEREUM ANCHOR SAMPLER (спостережуваність тижневого якоря)
# = ===================================================================
# Знімає те, чого якір про себе не каже сам: скільки печаток зависло в `:sent`,
# скільки чекає людини в `:manual_review`, скількох тижневих бракує, і чи є газ у
# гаманця, що їх підписує.
# Прилад, не тракт: у мережу йде одне читання балансу, у базу — хіба алерт про газ.
#
# ⛔ Дім цих вимірів — якір, а не грошовий монітор: тижневий якір переживає зріз
# грошового шляху, тож і його спостережуваність не сміє жити в коді, який зріжуть.
#
# Каденс — 15 хвилин, і він не довільний: правило stuck-sent читає `min_over_time[2h]`, і
# годинний `StuckSentAnchorSweeperWorker` лишав би в тому вікні одну-дві точки — тому він
# лагодить, а семплить цей воркер. Нуля після рестарту вікно не бачить: job-процес знімає
# стан ще до першого скрейпу (`publish_state`, `config/initializers/sidekiq.rb`).
class EthereumAnchorSamplerWorker
  include Sidekiq::Job

  # `retry: 1` — пропущений зріз нічого не губить (наступний за чверть години); повтор
  # дістає лише збій газової ноги, що не є збоєм читання, — решту воркер озвучує сам.
  sidekiq_options queue: "web3_low", retry: 1

  # Гаманець якоря у формі реєстру oracle-гаманців — у такому вигляді його читає й
  # операторський зонд `rake treasury:balances`.
  WALLET = {
    network: "ethereum", signer: "anchor",
    env_rpc_key: "ALCHEMY_ETHEREUM_RPC_URL", role: :anchor,
    currency: "ETH", decimals: 18
  }.freeze
  GAS_LABELS = WALLET.slice(:network, :signer).freeze
  RPC_TIMEOUT = 10

  # Дві ноги, кожна зі своїм голосом, і жодна не заручниця іншої: глибини — штамп і
  # правило на його застій; газ — лічильник на збої читання, а будь-який інший його
  # збій летить у Sidekiq.
  def perform
    sample_depths
    sample_gas
  end

  # Нульовий приріст лише народжує ряд збоїв читання: інакше його народжував би перший збій, одразу одиницею, і
  # `increase()` правила того збою не бачив би.
  def publish_state
    SilkenNet::Metrics::TREASURY_CHECK_ERRORS_TOTAL.increment(by: 0, labels: GAS_LABELS)
    SilkenNet::Metrics::ETHEREUM_ANCHOR_STUCK_SENT_DEPTH.set(EthereumAnchor.stuck_sent.count)
    SilkenNet::Metrics::ETHEREUM_ANCHOR_MANUAL_REVIEW_DEPTH.set(EthereumAnchor.status_manual_review.count)
    SilkenNet::Metrics::ANCHOR_MISSED_WEEKS.set(missed_weeks)
  end

  private

  # Штамп свідчить саме про ці три виміри й стоїть ПІСЛЯ всіх: збій тут ковтається,
  # і голосом стає штамп, що не просунувся.
  def sample_depths
    publish_state
    SilkenNet::Metrics::ETHEREUM_ANCHOR_SAMPLE_TIMESTAMP.set(Time.current.to_i)
  rescue StandardError => e
    Rails.logger.warn "⚠️ [ARCH.66] Глибини якоря не знято (сам якір НЕ зачеплено): #{e.class}: #{e.message}"
  end

  # [S6.6] Скількох тижневих печаток бракує НА ЦЮ МИТЬ: повні тижні понад добу запасу на
  # ретраї й фіналізацію. Вік — від `created_at` останньої :confirmed, тобто миті, коли стан
  # ЗНЯТО, а не підтверджено: дослана тижнем пізніше печатка запечатує старий стан. Лише
  # :confirmed — завислий :sent розриву не маскує [ARCH.66].
  # Доки не підтверджено жодної — від першого рядка з `nonce`, тобто від першої спроби broadcast:
  # доти тут стояв нуль, і правило мовчало, коли обидва перші якорі canopy відкотились. Слот без
  # ключа, контракту чи газу такого рядка не має й мовчить.
  def missed_weeks
    since = EthereumAnchor.status_confirmed.maximum(:created_at) ||
            EthereumAnchor.where.not(nonce: nil).minimum(:created_at)
    return 0 if since.nil?

    [ ((1.day.ago - since) / 1.week).floor, 0 ].max
  end

  # Газ гаманця якоря: ґейджі балансу, алерт нижче порогу, закриття алерту на
  # ВИМІРЯНОМУ балансі над порогом. Поріг нуль означає «мінімуму не задано»: відношення
  # до порога тоді не існує, а будь-який виміряний баланс є одужанням.
  def sample_gas
    balance = read_balance
    return if balance.nil?

    SilkenNet::Metrics::ORACLE_BALANCE.set(balance, labels: GAS_LABELS)

    threshold = Ethereum::StateAnchorService.min_balance_wei
    ratio = threshold.positive? ? (balance.to_f / threshold).round(2) : nil
    SilkenNet::Metrics::ORACLE_BALANCE_RATIO.set(ratio, labels: GAS_LABELS) if ratio

    if balance < threshold
      EwsAlert.oracle_balance_low!(**GAS_LABELS, balance: native(balance), currency: WALLET[:currency],
                                                 min_threshold: native(threshold), ratio: ratio)
    else
      EwsAlert.oracle_balance_recovered!(**GAS_LABELS, balance: native(balance), threshold: native(threshold),
                                                       currency: WALLET[:currency])
    end
  end

  # Баланс у wei, або nil — коли якір на слоті не активовано (жодного бекенду підпису)
  # чи баланс не прочитано.
  #
  # ⛔ `rescue` тут накриває лише читання (деривацію адреси, пошук RPC і сам запит), і
  # лічильник із ним — лише «не змогли прочитати»: на цьому збої ґейдж не ставиться в
  # нуль і алерт не закривається, бо нуль означав би «гаманець порожній», а закриття —
  # «баланс відновлено». Збій порога чи запису алерту сюди не входить: він летить із
  # `perform` у Sidekiq під власним іменем.
  def read_balance
    address = Web3::OracleSigner.address_for(WALLET[:role])
    return nil if address.nil?

    Timeout.timeout(RPC_TIMEOUT) do
      Web3::RpcConnectionPool.client_for(WALLET[:env_rpc_key]).get_balance(address)
    end
  rescue StandardError => e
    SilkenNet::Metrics::TREASURY_CHECK_ERRORS_TOTAL.increment(labels: GAS_LABELS)
    Rails.logger.error "🛑 [ARCH.66] Газ гаманця якоря не прочитано: #{e.class}: #{e.message}"
    nil
  end

  def native(wei)
    format("%.6f", BigDecimal(wei.to_s) / 10**WALLET[:decimals])
  end
end
