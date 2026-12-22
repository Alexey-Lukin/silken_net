# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Single tree end-to-end flow" do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:tree_family) { create(:tree_family) }

  before do
    silence_broadcasts!(:tree_map)
    allow(AlertNotificationWorker).to receive(:perform_async)
    allow(EmergencyResponseService).to receive(:call)
  end

  describe "tree with cluster" do
    let!(:tree) { create(:tree, cluster: cluster, tree_family: tree_family) }

    # ⊕ [DOC-T.131 · W1] Гаманець дерева знято; на створенні лишається калібрування.
    it "creates a device calibration on tree creation" do
      expect(tree.device_calibration).to be_present
    end

    it "tracks voltage and last_seen_at" do
      expect(tree.last_seen_at).to be_nil
      tree.mark_seen!(3500)
      expect(tree.last_seen_at).to be_present
      expect(tree.latest_voltage_mv).to eq(3500)
    end

    # [ARCH.99] Наскрізний енергосигнал — тиша, не рівень: ні «відсотка заряду», ні
    # «низького живлення» з мВ VDDA тут не рахують — за LDO 3.3 В шина про запас мовчить,
    # крім холодного dropout (`03_01 §1.4`; з якою подією питання повертається — `Tree`).
    it "reads node energy end-to-end as silence, not as a level" do
      tree.update_columns(latest_voltage_mv: 3300, last_seen_at: Time.current)
      expect(tree.supply_voltage_mv).to eq(3300)
      expect(tree).to be_fresh_signal

      tree.update_columns(last_seen_at: (Tree::SILENCE_THRESHOLD + 1.hour).ago)
      expect(tree).not_to be_fresh_signal
      expect(Tree.silent).to include(tree)
    end
  end

  # ⚠️ [⚖️ 2026-07-30] Назва «standalone installation» БІЛЬШЕ НЕ описує продуктовий
  # сценарій: одиноке дерево (B2C) отримує ВЛАСНИЙ кластер із одного дерева, а не NULL —
  # інакше воно не провіжниться взагалі (ключ печатки OTA деривується з `cluster_id`). Блок
  # лишається регресійним захистом nil-гардів на ще-nullable колонці; читати його як
  # модель B2C не можна.
  describe "clusterless tree (nil-guard regression, NOT the B2C model)" do
    let!(:tree) { create(:tree, cluster: nil, tree_family: tree_family) }

    it "still tracks voltage" do
      tree.mark_seen!(4000)
      expect(tree.latest_voltage_mv).to eq(4000)
    end
  end
end
