# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = ===================================================================
# 💰 TREASURY MONITOR WORKER (Scheduled Oracle Wallet Health Check)
# = ===================================================================
# Періодично перевіряє баланси Oracle-підписантів грошового шляху (per-signer, INF.22;
# гаманець тижневого якоря знімає `EthereumAnchorSamplerWorker`):
#   - Polygon (MATIC) — MINTER (мінт SCC/SFC) + SLASHER + activation-gated aux
#   - Solana (SOL) — fee-payer мікро-винагород USDC
#   - Celo (CELO) — community rewards cUSD
#
# Оновлює Prometheus gauges та створює EwsAlert при критичних балансах.
# Запускається кожні 15 хвилин через Sidekiq scheduler.
class TreasuryMonitorWorker
  include ApplicationWeb3Worker
  sidekiq_options queue: "web3_low", retry: 3, lock: :until_executed

  def perform
    with_web3_error_handling("Treasury", "Oracle Wallets") do
      results = Treasury::MonitorService.call

      healthy = results.count { |r| r[:status] == :healthy }
      critical = results.count { |r| r[:status] == :critical }
      errored = results.count { |r| r[:status] == :error }

      Rails.logger.info "💰 [Treasury] Monitor complete: " \
                        "#{healthy} healthy, #{critical} critical, #{errored} errors"
    end
  end
end
