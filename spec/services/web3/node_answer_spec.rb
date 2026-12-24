# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# 🗣️ [ARCH.62, 2026-09-23] Один дім питання «вузол відповів про НАШ запит ⊥ провайдер
# зламався». Межа між двома множинами — безпека: REJECTED → безпечний `fail!`/re-send,
# ALREADY_SUBMITTED → ambiguous (tx могла полетіти), ніколи сліпий re-send.
RSpec.describe Web3::NodeAnswer do
  def rpc(message) = Eth::Client::RpcError.new(message, nil, -32_000)

  describe ".rejected?" do
    [
      "execution reverted: SafeERC20: transfer failed",
      "insufficient funds for gas * price + value",
      "Transaction gas limit is too low, try 74494!", # Amoy дослівно, 2026-09-05
      "exceeds block gas limit",
      "intrinsic gas too low",
      "gas required exceeds allowance (30000000)",
      "invalid sender",
      "out of gas",
      # Відмови за ціною: чайова над стелею · стеля під base fee · чайова під мінімумом вузла · повний пул.
      "max priority fee per gas higher than max fee per gas",
      "max fee per gas less than block base fee",
      "transaction gas price below minimum: gas tip cap 0, minimum needed 1",
      "transaction underpriced"
    ].each do |message|
      it "reads «#{message}» as a pre-broadcast rejection" do
        expect(described_class.rejected?(rpc(message))).to be true
      end
    end

    # Наш власний гард мусить читатись як вирок ноди — інакше він сам виробляє лімб.
    it "judges the TEXT, not the class — our own insufficient-funds guard counts" do
      expect(described_class.rejected?(Web3::KeySigner::InsufficientGasReserve.new("insufficient funds для ЦІЄЇ транзакції"))).to be true
    end

    # Межа double-spend тримається РІШЕННЯМ, а не даними: будь-який текст множини
    # ALREADY_SUBMITTED — і той, що збігся б з ОБОМА, — ніколи не «безпечний fail».
    [
      "nonce too low",
      "already known",
      "replacement transaction underpriced",
      "already imported",
      "replacement transaction underpriced: insufficient funds for gas * price + value"
    ].each do |message|
      it "does NOT read «#{message}» as a rejection (double-spend boundary)" do
        expect(described_class.rejected?(rpc(message))).to be false
      end
    end

    # Вузли пишуть по-різному: регістр і голе «revert» (без «execution») — теж відмови.
    it "matches case-insensitively and the bare «revert» form" do
      expect(described_class.rejected?(rpc("Execution Reverted"))).to be true
      expect(described_class.rejected?(rpc("VM Exception while processing transaction: revert"))).to be true
    end
  end

  describe ".already_submitted?" do
    %w[nonce\ too\ low already\ known replacement\ transaction\ underpriced already\ imported].each do |message|
      it "reads «#{message}» as ambiguous" do
        expect(described_class.already_submitted?(rpc(message))).to be true
      end
    end
  end

  # Половини тієї самої множини: tx у блоці ⊥ tx ще в мемпулі. Наступну з того самого ключа якір
  # шле лише на першій — на другій вона стала б у чергу й відкотилась.
  describe ".nonce_spent?" do
    it "is true only for the answer that proves a block, not the mempool" do
      expect(described_class.nonce_spent?(rpc("nonce too low: next nonce 8, tx nonce 7"))).to be true

      [ "already known", "already imported", "replacement transaction underpriced" ].each do |message|
        expect(described_class.nonce_spent?(rpc(message))).to be false
      end
    end
  end

  # Те саме речення вузла на першій відправці й на повторі означає різне: свіжий кадр чужого слота не займав, а на
  # повторі там лежить, можливо, наша ж попередня tx. Тому «already known» не сюди — він про саме цей кадр.
  describe ".first_send_refused?" do
    it "adds the taken nonce slot to the plain rejections, never the frame the node already holds" do
      [ "insufficient funds for gas * price + value", "nonce too low: next nonce 8, tx nonce 7", "replacement transaction underpriced" ]
        .each { |message| expect(described_class.first_send_refused?(rpc(message))).to be(true), message }

      [ "already known", "transaction already imported", "upstream request timeout" ]
        .each { |message| expect(described_class.first_send_refused?(rpc(message))).to be(false), message }
    end

    # Шлюз над кількома вузлами зліплює їхні відповіді: один кадр узяв, другий — ні. Кадр полетів.
    it "lets «already known» win over any refusal in the same answer" do
      [ "nonce too low", "replacement transaction underpriced", "insufficient funds for gas * price + value" ].each do |refusal|
        expect(described_class.first_send_refused?(rpc("all upstreams failed: [#{refusal}, already known]"))).to be(false), refusal
      end
    end
  end

  describe ".answered?" do
    it "is true for a node's JSON-RPC answer about our request" do
      expect(described_class.answered?(rpc("execution reverted"))).to be true
      expect(described_class.answered?(rpc("nonce too low"))).to be true
    end

    it "finds the node answer through a wrapping error's cause chain" do
      wrapped = begin
        begin
          raise rpc("insufficient funds for gas * price + value")
        rescue Eth::Client::RpcError
          raise StandardError, "DispatchError"
        end
      rescue StandardError => e
        e
      end

      expect(described_class.answered?(wrapped)).to be true
    end

    # Allowlist: невідома JSON-RPC-помилка лишається провайдерською — шлюз, що вже переслав
    # tx, теж відповідає JSON-RPC-помилкою (гоча `web3-pipeline` #40).
    it "is false for a JSON-RPC error that is not about our request" do
      expect(described_class.answered?(rpc("upstream request timeout"))).to be false
      expect(described_class.answered?(rpc("header not found"))).to be false
    end

    # Відповідь є лише тоді, коли вузол її ДАВ: той самий текст без JSON-RPC-обʼєкта —
    # не свідчення про здоровʼя провайдера.
    # Транспортний збій, піднятий усередині rescue відповіді, лишається ЗБОЄМ: найближча
    # мережева причина — транспорт, а не відповідь.
    it "is false for a transport error whose cause is a node answer" do
      timeout = begin
        begin
          raise rpc("execution reverted")
        rescue Eth::Client::RpcError
          raise Net::ReadTimeout
        end
      rescue Net::ReadTimeout => e
        e
      end

      expect(described_class.answered?(timeout)).to be false
    end

    it "is false for a transport error even when its text looks like an answer" do
      expect(described_class.answered?(IOError.new("insufficient funds"))).to be false
      expect(described_class.answered?(nil)).to be false
    end
  end

  # 🔴 [INF.22] Транспорт клієнта пулу — HTTPX, і він віддає з обриву ОБИДВА роди: свої класи
  # (фаза зʼєднання, DNS, таймаути) і сирі (`Errno::*`, `SocketError`, `IOError`, TLS посеред
  # запиту, `httpx/connection.rb`). Гілка обриву L1-якоря й поллер читають саме цей дім.
  describe ".transport? and the Transport rescue matcher" do
    {
      "HTTPX::ConnectionError" => HTTPX::ConnectionError.new("Connection refused"),
      "HTTPX::ResolveError (DNS — not a ConnectionError)" => HTTPX::ResolveError.new("Can't resolve host"),
      "HTTPX::TimeoutError" => HTTPX::TimeoutError.new(5, "Timed out after 5 seconds"),
      "raw Errno::ECONNRESET from a mid-request reset" => Errno::ECONNRESET.new,
      "raw OpenSSL::SSL::SSLError" => OpenSSL::SSL::SSLError.new("tlsv1 alert"),
      "SocketError" => SocketError.new("getaddrinfo"),
      "raw http-2 gem error from an h2 connection close" => HTTP2::Error::ConnectionClosed.new("connection closed"),
      "raw Errno::ETIMEDOUT from the connect phase" => Errno::ETIMEDOUT.new,
      "Net::ReadTimeout" => Net::ReadTimeout.new
    }.each do |label, error|
      it "#{label} is transport" do
        expect(described_class.transport?(error)).to be true
        expect(described_class::Transport === error).to be true
      end
    end

    {
      "a node answer (RpcError < IOError)" => Eth::Client::RpcError.new("nonce too low", nil, -32_000),
      "an HTTP status response (HTTPX::HTTPError)" => HTTPX::HTTPError.allocate,
      "a NoMethodError" => NoMethodError.new("undefined method 'body'")
    }.each do |label, error|
      it "#{label} is not transport" do
        expect(described_class.transport?(error)).to be false
        expect(described_class::Transport === error).to be false
      end
    end

    it "works as a rescue clause" do
      caught = begin
        raise HTTPX::ResolveError, "Can't resolve host"
      rescue described_class::Transport => e
        e
      end

      expect(caught).to be_a(HTTPX::ResolveError)
    end
  end
end
