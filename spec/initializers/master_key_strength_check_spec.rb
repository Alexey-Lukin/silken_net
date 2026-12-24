# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [SEC.9 · SEC.3] Станція прошивки виводить із майстра ключі плат, сервер — печатку OTA, тож корінь у них мусить
# бути той самий, а HKDF бере його побайтно. Гард, мʼякший за станцію, пускав би сервер на ключ, якого вона не
# візьме, — і виправлений на станції регістр дав би платам KPUB, якого сервер не підпише ніколи.
RSpec.describe "master_key_strength_check initializer" do # rubocop:disable RSpec/DescribeClass
  # На вже піднятому застосунку `after_initialize` виконує блок одразу.
  def boot_with(master_key)
    allow(Rails.env).to receive(:production?).and_return(true)
    original = ENV["PROVISIONING_MASTER_KEY"]
    ENV["PROVISIONING_MASTER_KEY"] = master_key
    load Rails.root.join("config/initializers/master_key_strength_check.rb").to_s
  ensure
    ENV["PROVISIONING_MASTER_KEY"] = original
  end

  it "boots on a key made by the recipe" do
    expect { boot_with(SecureRandom.hex(32)) }.not_to raise_error
  end

  {
    "absent"        => nil,
    "weak"          => "00" * 32,
    "in upper case" => SecureRandom.hex(32).upcase,
    "padded"        => "#{SecureRandom.hex(32)} "
  }.each do |kind, master_key|
    it "refuses to boot on a key the flashing station would not take: #{kind}" do
      expect { boot_with(master_key) }.to raise_error(SecurityError, /\[SEC\.9\].*PROVISIONING_MASTER_KEY/)
    end
  end

  # Мʼякша перевірка в деплої — це зелений verify-secrets і контейнер, що гине на буті.
  it "is asked for in the same form by verify-secrets of both deploy workflows" do
    form = FactoryFlashing::MasterKeySource::EnvAdapter::KEY_FORMAT.source.sub("\\A", "^").sub("\\z", "$")

    %w[.github/workflows/deploy.yml .github/workflows/deploy-production.yml].each do |workflow|
      asked = Rails.root.join(workflow).read[/"\$PROVISIONING_MASTER_KEY" =~ (\S+)/, 1]
      expect(asked).to eq(form), "#{workflow}: #{asked.inspect} замість #{form}"
    end
  end
end
