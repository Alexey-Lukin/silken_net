# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Web3
  # =========================================================================
  # 🔑 ORACLE SIGNER (SEC.17 seam — role → signer)
  # =========================================================================
  # Один дім деривації підписанта для EVM-шляхів. Доти `Eth::Key.new(priv: ENV.fetch(...))`
  # жив інлайном у 7 сервісах (12 `sender_key`-call-sites) — нуль спільного власника, тож
  # підміна бекенду підпису вимагала б 7 правок.
  #
  # Бекенд один — `LocalEnvSigner`: `Eth::Key` із plaintext deploy-ENV (`06_04 §5.5`).
  # ⊕ [DOC-T.131 · W1] Роль `:minter` і її Cloud-KMS-бекенд (`KmsSigner`, key-version з
  # `ORACLE_MINTER_KMS_KEY_VERSION`) знято разом із мінтом; лишається роль `:anchor`
  # (тижневий L1-якір), ENV-ключована за побудовою (тіло — тег `pre-w1-cut-2026-12-04`).
  #
  # ⛔ КОЖНЕ ім'я ENV-ключа написане ЛІТЕРАЛОМ у `case` (`ENV.fetch` з рядком-константою),
  # по одному на роль — і це НЕ стиль. `spec/deploy/env_fetch_declaration_spec.rb`
  # сканує `app/**` статично саме за цією текстовою формою й рахує SET-DIFF проти
  # `config/deploy.yml` / Kamal-ланцюга. Табличний lookup
  # (`ENV.fetch(ROLE_ENVS[role])`) вивів би змінну зі сканованої множини, і
  # гейт став би зеленим ВТРАТИВШИ ЗМІННУ.
  # Дзеркально: додаєш роль — додаєш літерал, інакше ключ не гейтований.
  # ⚠️ Той скан читає й КОМЕНТАРІ — приклад-заглушка з великих літер у лапках тут
  # сам став би «змінною», якої нема на жодній поверхні (виміряно 2026-08-26).
  #
  # ⚠️ `class << self` (а не `module_function`): `for` — ключове слово Ruby, і
  # копія без явного отримувача розпарсилась би як `for`-цикл.
  # =========================================================================
  module OracleSigner
    class << self
      # @param role [Symbol] :anchor
      # @return [Web3::KeySigner] `LocalEnvSigner`
      # @raise [KeyError] коли ENV-ключ ролі відсутній на цій поверхні (fail-loud, INF.12)
      # @raise [ArgumentError] на невідому роль
      def for(role)
        LocalEnvSigner.new(env_private_key(role))
      end

      # The read-only consumers' form (the balance sampler and the operator probe): `nil` when
      # the role holds no key — there «not activated» is a state, not a failure — else the
      # address the signer would sign from.
      # @return [Eth::Address, nil]
      def address_for(role)
        resolvable?(role) ? self.for(role).address : nil
      end

      # @return [Boolean] does this surface hold a key for the role?
      def resolvable?(role)
        env_private_key(role).present?
      rescue KeyError
        false
      end

      private

        def env_private_key(role)
          case role
          when :anchor then ENV.fetch("ETHEREUM_ANCHOR_PRIVATE_KEY")
          else raise ArgumentError, "Невідома signer-роль: #{role.inspect}"
          end
        end
    end
  end
end
