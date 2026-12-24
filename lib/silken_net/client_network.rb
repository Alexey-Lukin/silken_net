# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module SilkenNet
  # [SEC.32] Один клієнт для того, хто лічить за адресою. IPv6 роздають мережами: власник /64 міняє адресу
  # щозапиту, і ліміт на повну адресу не спрацьовує ніколи.
  module ClientNetwork
    def self.of(address)
      # `native` спершу: `::ffff:a.b.c.d` — це IPv4, а зведені до /64 вони всі стали б одним клієнтом.
      ip = IPAddr.new(address).native
      ip.ipv6? ? ip.mask(64).to_s : ip.to_s
    rescue IPAddr::Error
      address
    end
  end
end
