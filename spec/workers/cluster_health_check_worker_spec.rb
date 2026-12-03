# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe ClusterHealthCheckWorker, type: :worker do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }

  describe "#perform" do
    # Денормалізований `active_trees_count` показують API й сторінки кластера, договору,
    # організації, списки дерев і шлюзів, а тримають його `Tree`-колбеки — тож
    # `update_all`/`update_columns` їх обходять. Звірка їде в проході, що вже обходить
    # кластери, — нуль воркерів, нуль розкладу.
    describe "active_trees_count drift audit" do
      before { silence_side_effects!(:cluster_health_recalc) }

      it "stays silent while the counter matches the live COUNT" do
        create(:tree, cluster: cluster)
        allow(Rails.logger).to receive(:error)

        described_class.new.perform

        expect(Rails.logger).not_to have_received(:error).with(/tree-count drift/)
      end

      # Мутація писача — рівно та форма, що обходить колбеки й через яку клас існує.
      it "names the cluster when the counter drifted from the live COUNT" do
        create(:tree, cluster: cluster)
        Cluster.where(id: cluster.id).update_all(active_trees_count: 99)
        allow(Rails.logger).to receive(:error)

        described_class.new.perform

        expect(Rails.logger).to have_received(:error).with(/tree-count drift.*##{cluster.id}/)
      end

      # 🔴 Прилад не сміє валити прохід: без цього гарду збій метрики (Redis/registry)
      # зупиняв би перерахунок `health_index` ВСІХ наступних кластерів.
      it "never lets a broken probe abort the pass over the remaining clusters" do
        create(:tree, cluster: cluster)
        other = create(:cluster, organization: organization)
        Cluster.where(id: cluster.id).update_all(active_trees_count: 99)
        allow(SilkenNet::Metrics::CLUSTER_TREE_COUNT_DRIFT).to receive(:set).and_raise(StandardError, "registry down")
        allow(Rails.logger).to receive(:warn)
        recalculated = []
        allow_any_instance_of(Cluster).to receive(:recalculate_health_index!) { |c, _| recalculated << c.id }

        expect { described_class.new.perform }.not_to raise_error

        expect(Rails.logger).to have_received(:warn).with(/tree-count drift.*не вдалась/)
        expect(recalculated).to include(cluster.id, other.id)
      end
    end

    # 🔴 [ARCH.100] Регрес. Дефолтна доба мусить бути тією, якою інсайти ЗАПИСАНО, а не
    # «вчора» в поясі кластера.
    #
    # ⚠️ Час заморожено НАВМИСНО: дві дати розходяться лише у вікні `UTC-година < |offset|`,
    # тож на живому годиннику цей пін дві третини доби був би зеленим на зламаному коді.
    context "with no date_string (the nightly cron path)" do
      let(:cluster) do
        create(:cluster, organization: organization,
                         time_zone: "America/Manaus")
      end

      it "anchors the recalculation on the reporting date, not the cluster's local yesterday" do
        travel_to(Time.utc(2026, 8, 13, 2, 0, 0)) do
          cluster
          expected = AiInsight.reporting_date
          stale = Time.use_zone("America/Manaus") { Date.yesterday }
          expect(stale).not_to eq(expected) # ліхтар: інакше приклад стереже порожнечу

          expect_any_instance_of(Cluster).to receive(:recalculate_health_index!).with(expected)

          described_class.new.perform(nil)
        end
      end
    end

    context "with explicit date_string parameter" do
      it "parses the date_string and passes it to the recalculation" do
        cluster
        expect_any_instance_of(Cluster).to receive(:recalculate_health_index!).with(Date.parse("2026-06-15"))

        described_class.new.perform("2026-06-15")
      end
    end
  end
end
