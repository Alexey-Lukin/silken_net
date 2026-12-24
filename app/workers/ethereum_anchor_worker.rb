# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

class EthereumAnchorWorker
  include ApplicationWeb3Worker

  # Web3 Low черга — повільні L1 Ethereum транзакції (1 раз на тиждень).
  # Retry: 5 спроб з автоматичним backoff (вирівняно з іншими Web3 воркерами).
  # Дедуплікації на рівні черги немає (⚖️ 2026-12-17, ARCH.59 — Sidekiq Enterprise не
  # купуємо), і вона тут не потрібна: `Ethereum::StateAnchorService` тримає лок прогону
  # (сесійний advisory-лок Postgres, `RUN_LOCK_KEY`) — одночасний прогін кидає
  # `RunInProgress`, нічого не записавши, і його повторить ретрай, — а під локом
  # DOUBLE-ANCHOR GUARD (`EthereumAnchor.in_flight` → resume або вихід) і персистований
  # nonce проти double-send [ARCH.66].
  sidekiq_options queue: "web3_low", retry: 5

  def perform
    with_web3_error_handling("Ethereum", "L1 State Anchor") do
      Ethereum::StateAnchorService.new.anchor_to_l1!
    end
  rescue StandardError => e
    Rails.logger.error "🛑 [EthereumAnchor] L1 anchoring failed: #{e.message}"
    raise
  end
end
