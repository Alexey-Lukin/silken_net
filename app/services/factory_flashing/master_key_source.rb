# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [SEC.3] Factory Flashing — pluggable PROVISIONING_MASTER_KEY source.
#
# The Factory Flashing tool must obtain the master key to derive per-device
# keys, but it should never assume *how* the operator surfaces it. The two
# documented options in docs/03_06 §5 A are:
#
#   1. EnvAdapter        — read PROVISIONING_MASTER_KEY directly from ENV.
#                          Acceptable for dev / lab; production use requires
#                          the WeakKeyDetector gate (SEC.9) to refuse known
#                          test vectors. The server's boot guard judges its own
#                          copy with the same adapter.
#   2. BitwardenAdapter  — short-lived token (TTL 15 min) issued by
#                          Bitwarden Secrets Manager. Live integration is
#                          out of scope for this iteration; the adapter
#                          raises NotImplementedError so callers can wire it
#                          without committing the implementation.
#
# Adding a third adapter (HSM injection — 03_06 §5 A.1) is a matter of
# implementing #fetch_master_key with the same nil-safe contract.
module FactoryFlashing
  module MasterKeySource
    # Raised when the configured adapter cannot surface a usable master key.
    class UnavailableError < StandardError; end

    class Base
      # Returns the raw master-key bytes (ASCII-8BIT) or raises UnavailableError.
      # Adapters MUST validate against Security::WeakKeyDetector before returning.
      def fetch_master_key
        raise NotImplementedError, "#{self.class.name} must implement #fetch_master_key"
      end
    end

    class EnvAdapter < Base
      ENV_NAME = "PROVISIONING_MASTER_KEY"
      # Форма рецепта `SecureRandom.hex(32)` (03_05 §3.1а). HKDF бере ключ побайтно, тож обрізок, пробіл,
      # перенос рядка чи інший регістр — це ІНШИЙ корінь: плата дошилась би до «completed» і не чула б флоту.
      KEY_FORMAT = /\A[0-9a-f]{64}\z/

      def fetch_master_key
        value = ENV[ENV_NAME]
        raise UnavailableError, "#{ENV_NAME} ENV is blank" if value.blank?

        weakness = Security::WeakKeyDetector.detect(value, hint: ENV_NAME)
        raise UnavailableError, "#{ENV_NAME} rejected: #{weakness}" if weakness

        unless value.match?(KEY_FORMAT)
          raise UnavailableError, "#{ENV_NAME} rejected: #{value.length} characters, expected exactly 64 lowercase hex " \
                                  "(SecureRandom.hex(32)) — mangled in transit? Take it from the vault again, do not mend it by hand"
        end

        value
      end
    end

    class BitwardenAdapter < Base
      # TODO(SEC.3): Implement Bitwarden Secrets Manager integration.
      #   - exchange short-lived PROVISIONING_SESSION_TOKEN (TTL 15 min) for
      #     PROVISIONING_MASTER_KEY via the Secrets Manager CLI `bws` (machine-account
      #     token BWS_ACCESS_TOKEN — not `bw`, the Password Manager CLI) or its API,
      #   - cache result only in memory for the duration of one session,
      #   - call Security::WeakKeyDetector before returning,
      #   - on failure raise UnavailableError with the upstream reason.
      def fetch_master_key
        raise NotImplementedError, "BitwardenAdapter is a planned source — see SEC.3 design doc 03_06 §5 A.2"
      end
    end

    # Default factory used when callers do not pass an explicit adapter.
    def self.default
      EnvAdapter.new
    end

    # Форму ключа судить адаптер, а чи це майстер флоту — лише сам флот: KEYB і KPUB виводяться з майстра, а в базу не
    # лягають. Свідок — плата, яку дошито останньою серед `sessions`: на сесії лежить контрольне значення майстра, і ні
    # ратчет, ні нова епоха ключа його не міняють. Каже вона про ключі, що на ній ЗАРАЗ: перешивка, яка впала вже після
    # їх запису, теж лишила значення. Повертає імʼя плати, коли майстер інший; nil — той самий або звіряти нема з чим.
    # Кого питати, вирішує викликач: завод — усі плати, бо Королева живе на тому ж майстрі; OTA — лише дерева кластера,
    # бо печатку звіряють вони, а перешита Королева за непрошитий ліс не свідчить.
    # Сесія без значення не свідчить, і судить попередня: чиїм майстром її дошито, ніхто не записав, а відмова сказала б
    # людині «чужий» про те, чого не міряли. Живий прогін її не лишає — `complete!` без значення не виконається.
    def self.foreign_witness(sessions, master_key: nil)
      told = sessions.where.not(master_key_check: nil).order(:completed_at)
      board = told.completed.last&.device_uid
      return if board.nil?

      check = HardwareKeyService.derive_master_check(master_key: master_key)
      board unless ActiveSupport::SecurityUtils.secure_compare(told.where(device_uid: board).last.master_key_check, check)
    end
  end
end
