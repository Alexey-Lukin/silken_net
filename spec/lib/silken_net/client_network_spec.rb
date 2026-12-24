# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe SilkenNet::ClientNetwork do
  # Орендований сервер володіє всією /64 і міняє адресу щозапиту — для ліміту це один клієнт.
  it "sees one client behind every address of an IPv6 /64" do
    expect(described_class.of("2001:db8:1:2:aaaa::1")).to eq(described_class.of("2001:db8:1:2:ffff:1:2:3"))
    expect(described_class.of("2001:db8:1:2::1")).not_to eq(described_class.of("2001:db8:1:3::1"))
  end

  # Сокет з подвійним стеком пише IPv4 як `::ffff:a.b.c.d`: зведені до /64, вони всі стали б одним клієнтом.
  it "keeps every IPv4 address its own, however the socket spells it" do
    expect(described_class.of("203.0.113.7")).to eq("203.0.113.7")
    expect(described_class.of("::ffff:203.0.113.7")).to eq("203.0.113.7")
  end

  it "hands back what is not an address" do
    expect([ described_class.of("not_an_ip"), described_class.of(nil) ]).to eq([ "not_an_ip", nil ])
  end
end
