# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Дім правила «чи це Ethereum-адреса»: два шари — форма (`0x` + 40 hex) + EIP-55
# контрольна сума [ARCH.56]. Читач — boot-guard (`Security::Web3NetworkGuard`), що звіряє
# env-адреси (адресу контракту якоря) тим самим кодом.
#
# Правило суми — сам EIP-55, рахує гем `eth`: адреса в ОДНОМУ регістрі (все-нижній або
# все-верхній) суми не несе, тож приймається як є; mixed-case суму НЕСЕ, тож вона мусить
# збігтися. Саме цим ловиться друкарська помилка, яку shape-regex пропускав: 40 hex
# лишаються 40 hex, а адреса вже чужа.
#
# ⊕ [DOC-T.131 · W1] Макро моделі `validates_eth_address` (і два ключі `errors.messages.*`)
# знято разом з останніми трьома носіями — `Organization.crypto_public_address`, `Wallet`,
# `BlockchainTransaction`; перша нова адресна колонка поверне його (тіло — тег
# `pre-w1-cut-2026-12-04`).
module EthAddressValidatable
  ETH_ADDRESS_FORMAT = /\A0x[a-fA-F0-9]{40}\z/

  # EIP-55 ПОВЕРХ форми, не замість неї: `Eth::Address` толерує адресу без `0x`-префікса
  # (сам його дописує), а наш regex — ні, тож shape лишається за regex'ом.
  def self.eip55_valid?(address)
    Eth::Address.new(address.to_s).valid?
  rescue Eth::Address::CheckSumError
    false
  end
end
