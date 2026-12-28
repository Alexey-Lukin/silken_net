# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module SilkenNet
  module LoadTest
    # = ===================================================================
    # 🌱 Provisioning — тимчасовий realistic бенчмарк-кластер для drain-bench
    # = ===================================================================
    # M дерев із власними ключами під однією Королевою, ensure партиції (drain пише
    # created_at=now), teardown за тегом. Runtime-safe raw-AR — bin/coap_load поза
    # RSpec, тож без FactoryBot; дзеркалить db/seeds.rb.
    class Provisioning
      Result = Struct.new(:gateway, :trees, :cluster, :organization, :tag, keyword_init: true)

      # Високий DID-діапазон — не колізує з db:seed. Справжній DID (хеш на всі 32 біти) влучити сюди може: тоді
      # `create!` відмовить за унікальністю, чужого не перезаписавши.
      DID_BASE = 0x0F00_0000

      class << self
        def provision(trees:, tag: SecureRandom.hex(4))
          raise ArgumentError, "trees має бути >= 1 (drain-каскад потребує дерев)" unless trees.positive?

          purge_leftovers! # crash-recovery: попередній прогін міг лишити хвіст
          ensure_partitions!

          org, cluster, family = provision_context(tag)
          gateway = provision_gateway(cluster, tag)
          tree_records = Array.new(trees) { |i| provision_tree(cluster, family, i) }

          Result.new(gateway: gateway, trees: tree_records, cluster: cluster, organization: org, tag: tag)
        end

        def teardown(result)
          # dependent: destroy на Tree → hardware_key + telemetry_logs + calibration.
          result.trees.each(&:destroy)
          ::HardwareKey.where(device_uid: result.gateway.uid).delete_all
          result.gateway.destroy
          result.cluster.destroy
          ::TreeFamily.where(name: "loadtest-family-#{result.tag}").delete_all
          result.organization.destroy
        end

        # Попередня+поточна+наступна партиція — усі три дає worker. Спиратись на
        # календар `db/structure.sql` тут БІЛЬШЕ НЕ МОЖНА: дамп несе лише те, що
        # існувало на його момент, і разова прибирачка 2026-09-01 це показала.
        def ensure_partitions!
          PartitionMaintenanceWorker.new.perform
        end

        private

        # Хвіст — за міткою ВЛАСНОГО кластера, ніколи за діапазоном DID чи UID: справжній пристрій, що влучив би в
        # нього, втратив би ключ і телеметрію назавжди. Ключі йдуть слідом за пристроєм (`dependent: :destroy`).
        def purge_leftovers!
          ::Cluster.where(region: "loadtest").find_each do |cluster|
            cluster.trees.find_each(&:destroy)
            cluster.gateways.find_each(&:destroy)
            cluster.destroy
          end
          ::TreeFamily.where("name LIKE ?", "loadtest-family-%").delete_all
          ::Organization.where("name LIKE ?", "loadtest-org-%").find_each(&:destroy)
        rescue StandardError => e
          Rails.logger.warn "[LoadTest::Provisioning] leftover purge skipped: #{e.message}"
        end

        def provision_context(tag)
          org = ::Organization.create!(
            name: "loadtest-org-#{tag}", billing_email: "loadtest-#{tag}@example.com"
          )
          cluster = ::Cluster.create!(
            organization: org, name: "loadtest-cluster-#{tag}", region: "loadtest", time_zone: "UTC"
          )
          family = ::TreeFamily.create!(name: "loadtest-family-#{tag}")
          [ org, cluster, family ]
        end

        def provision_gateway(cluster, tag)
          # З мітки прогону, не сталий: батч, що лишився в черзі від минулого, мусить відпасти як невідоме джерело, а не
          # дістатись новій Королеві, яка прочитає його своїм ключем у сміття.
          uid = "SNET-Q-#{tag.upcase}"
          gateway = ::Gateway.create!(
            uid: uid, ip_address: "127.0.0.1", latitude: 49.4, longitude: 32.0,
            cluster: cluster, config_sleep_interval_s: 3600,
            last_seen_at: Time.current, state: :active
          )
          # Queen-канал: AES-256 (32 байти) — цим ключем drain-bench шифрує батч.
          ::HardwareKey.create!(
            device_uid: uid,
            aes_key_hex: SecureRandom.hex(32).upcase,
            lorenz_seed_hex: SecureRandom.hex(32).upcase
          )
          gateway
        end

        def provision_tree(cluster, family, index)
          did = format("SNET-%08X", DID_BASE + 1 + index)
          tree = ::Tree.create!(
            did: did, latitude: 49.4, longitude: 32.0, cluster: cluster, tree_family: family
          )
          # Tree LoRa-канал AES-128 (16 байт); distinct K_seed → distinct Lorenz.
          ::HardwareKey.create!(
            device_uid: did,
            aes_key_hex: SecureRandom.hex(16).upcase,
            lorenz_seed_hex: SecureRandom.hex(32).upcase
          )
          tree
        end
      end
    end
  end
end
