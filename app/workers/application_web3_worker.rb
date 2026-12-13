# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# = ===================================================================
# 🌐 APPLICATION WEB3 WORKER (Base Module for All Blockchain Workers)
# = ===================================================================
# Централізований фундамент для всіх Web3/blockchain воркерів SilkenNet.
# Забезпечує:
# - Стандартизовану обробку RPC-помилок (timeouts, connection failures)
# - Структуроване логування з ідентифікацією мережі
# - Дефолтні Sidekiq-опції для Web3 черги
#
# ⛔ Після зрізу W1 (DOC-T.131) на модулі стоять воркери тижневого якоря
# `EthereumAnchorWorker` і `EthereumAnchorConfirmationWorker` — вони беруть звідси
# `RPC_TRANSIENT_ERRORS`, `with_web3_error_handling`, `within_rpc_limit` (а з ними те,
# на що вони спираються тут: `WEB3_RPC_LIMITER`, `log_web3_error`) і сам
# `include Sidekiq::Job`. Грошові хелпери (`find_telemetry_log_with_pruning`,
# `find_blockchain_tx_with_pruning`) пішли разом із мінт-воркерами, дефолтна черга —
# єдина жива web3-черга `web3_low` (черги `web3_critical`/`web3`/`web3_emission` знято).
#
# Використання:
#   class MyChainWorker
#     include ApplicationWeb3Worker
#     sidekiq_options queue: "web3_low", retry: 10  # Override defaults
#
#     def perform(...)
#       with_web3_error_handling("Ethereum", "Anchor ##{anchor_id}") do
#         # RPC call
#       end
#     end
#   end
module ApplicationWeb3Worker
  extend ActiveSupport::Concern

  # Стандартні RPC-помилки, що виникають при взаємодії з блокчейн-нодами.
  # Ці помилки є тимчасовими (transient) і завжди повинні ретраїтись через Sidekiq.
  # Включає як HTTPX-специфічні помилки (основний HTTP-клієнт), так і
  # Net::HTTP-помилки (для сумісності з бібліотеками, що можуть їх кидати).
  RPC_TRANSIENT_ERRORS = [
    HTTPX::TimeoutError,
    HTTPX::ConnectionError,
    Web3::NodeAnswer::Transport, # [INF.22] решта транспорту — DNS, TLS, HTTP/2 — за домом питання (#41)
    Net::OpenTimeout,
    Net::ReadTimeout,
    Errno::ECONNREFUSED,
    Errno::ECONNRESET,
    IOError
  ].freeze

  included do
    include Sidekiq::Job
    sidekiq_options queue: "web3_low", retry: 5
  end

  # [SIDEKIQ ENTERPRISE]: Глобальний RPC Rate Limiter.
  # Обмежує ВСІХ Web3 воркерів до 50 запитів/секунду сумарно.
  # Захищає від HTTP 429 (Too Many Requests) від Alchemy/Infura/QuickNode.
  #
  # В production: Sidekiq Enterprise використовує Redis для розподіленого
  # лімітування між усіма процесами Sidekiq (Heroku/Kamal dyno'ами).
  # В test/dev: shim з config/initializers/sidekiq_pro.rb просто виконує блок.
  #
  # wait: 5 означає, що воркер чекатиме до 5 секунд на вільний слот,
  # перш ніж кинути Sidekiq::Limiter::OverLimit (яку Enterprise middleware
  # автоматично перетворює на reschedule).
  WEB3_RPC_LIMITER = Sidekiq::Limiter.window("web3_rpc", 50, :second, wait: 5)

  # Обгортка для RPC-взаємодій з блокчейном.
  # [RATE LIMITED]: Автоматично обмежує частоту RPC-запитів через Enterprise Limiter.
  # Забезпечує уніфіковане логування та гарантує re-raise для Sidekiq retry.
  #
  # @param chain_name [String] назва мережі для логування (e.g., "Polygon", "Ethereum")
  # @param resource_info [String, nil] опціональний контекст ресурсу (e.g., "Anchor #123")
  # @yield блок з RPC-операціями
  def with_web3_error_handling(chain_name, resource_info = nil)
    within_rpc_limit do
      yield
    end
  rescue Sidekiq::Limiter::OverLimit
    # Sidekiq Enterprise middleware автоматично перепланує джобу.
    context = resource_info ? " for #{resource_info}" : ""
    Rails.logger.warn "⏱️ [#{chain_name}] RPC rate limit exceeded#{context}. Job rescheduled by Enterprise."
    raise
  rescue HTTPX::TimeoutError => e
    SilkenNet::Metrics::RPC_ERRORS_TOTAL.increment(labels: { network: chain_name, error_type: "timeout" })
    log_web3_error("⏱️", chain_name, "RPC Timeout", resource_info, e)
    raise
  rescue HTTPX::ConnectionError => e
    SilkenNet::Metrics::RPC_ERRORS_TOTAL.increment(labels: { network: chain_name, error_type: "connection" })
    log_web3_error("🔌", chain_name, "RPC Connection Error", resource_info, e)
    raise
  rescue Net::OpenTimeout, Net::ReadTimeout => e
    SilkenNet::Metrics::RPC_ERRORS_TOTAL.increment(labels: { network: chain_name, error_type: "timeout" })
    log_web3_error("⏱️", chain_name, "RPC Timeout", resource_info, e)
    raise
  rescue Errno::ECONNREFUSED, Errno::ECONNRESET, IOError => e
    # [ARCH.62] `RpcError < IOError`: відповідь вузла про НАШ запит — не обрив зʼєднання;
    # метрика мусить мовчати на ній (дім предиката — `Web3::NodeAnswer`).
    unless Web3::NodeAnswer.answered?(e)
      SilkenNet::Metrics::RPC_ERRORS_TOTAL.increment(labels: { network: chain_name, error_type: "connection" })
    end
    log_web3_error("🔌", chain_name, "RPC Connection Error", resource_info, e)
    raise
  end

  # Хелпер для прямого доступу до Enterprise Rate Limiter.
  # Використовується воркерами, що не викликають with_web3_error_handling
  # (EthereumAnchorConfirmationWorker).
  #
  # @yield блок з RPC-операціями
  def within_rpc_limit(&block)
    WEB3_RPC_LIMITER.within_limit(&block)
  end

  private

  def log_web3_error(icon, chain_name, error_type, resource_info, exception)
    context = resource_info ? " for #{resource_info}" : ""
    Rails.logger.error "#{icon} [#{chain_name}] #{error_type}#{context}: #{exception.message}"
  end
end
