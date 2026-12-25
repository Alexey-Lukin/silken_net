# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe FactoryFlashing::TreeResolver do
  # golden g1 (заморожено обабіч — did_derivation_spec ↔ test_did_derive.c)
  let(:uid) { "0039002F3138511538323634" }
  let(:did) { "SNET-80B12004" }
  let(:cluster) { create(:cluster) }
  let(:family)  { create(:tree_family) }

  describe ".resolve! — чотири долі кремнію" do
    it "створює дерево з деривованим DID + кремнієвим паспортом" do
      tree = described_class.resolve!(uid_hex: uid, cluster_id: cluster.id, tree_family_id: family.id)

      expect(tree.did).to eq(did)
      expect(tree.silicon_uid_hex).to eq(uid)
      expect(tree.cluster_id).to eq(cluster.id)
      expect(tree.tree_family_id).to eq(family.id)
    end

    # ⚖️ Плата зі столу — ще не дерево в лісі: перевірена й вимкнена, вона мовчить законно, а число активних іде в якір L1.
    it "народжує дерево сплячим: ні в числі активних, ні під сторожем тиші" do
      tree = described_class.resolve!(uid_hex: uid, cluster_id: cluster.id, tree_family_id: family.id)
      tree.mark_seen!(at: 2.days.ago)

      expect(tree.reload).to be_dormant
      expect(cluster.reload.active_trees_count).to eq(0)
      expect(Tree.silent).to be_empty
    end

    it "відмовляє create без cluster/family (ключ печатки OTA + NOT NULL передумови)" do
      expect { described_class.resolve!(uid_hex: uid) }
        .to raise_error(described_class::MissingAttributesError, /CLUSTER_ID/)
      expect(Tree.find_by(did: did)).to be_nil
    end

    it "відмовляє create і коли бракує лише family (cluster даний)" do
      expect { described_class.resolve!(uid_hex: uid, cluster_id: cluster.id) }
        .to raise_error(described_class::MissingAttributesError, /TREE_FAMILY_ID/)
    end

    it "всиновлює чип legacy-деревом без паспорта (bind)" do
      legacy = create(:tree, did: did, silicon_uid_hex: nil)

      expect(described_class.resolve!(uid_hex: uid)).to eq(legacy)
      expect(legacy.reload.silicon_uid_hex).to eq(uid)
    end

    it "re-flash того самого чипа — ідемпотентний no-op" do
      tree = create(:tree, did: did, silicon_uid_hex: uid)

      expect(described_class.resolve!(uid_hex: uid)).to eq(tree)
      expect(tree.reload).to have_attributes(silicon_uid_hex: uid, status: "active") # зняте з дерева на джиг — не нове
    end

    it "чужий чип під тим самим DID → CollisionError (quarantine, без записів)" do
      create(:tree, did: did, silicon_uid_hex: "AAAAAAAABBBBBBBBCCCCCCCC")

      expect { described_class.resolve!(uid_hex: uid) }
        .to raise_error(described_class::CollisionError, /quarantine/)
      expect(Tree.find_by(did: did).silicon_uid_hex).to eq("AAAAAAAABBBBBBBBCCCCCCCC")
    end

    # [SEC.3] Ключі сесія бере від кластера РЯДКА, тож env партії, що каже інше, — відмова:
    # доти конвеєр мовчки відкидав його й шив плату ключами старого кластера.
    describe "наявне дерево проти env партії" do
      let(:batch_cluster) { create(:cluster) }

      it "інший CLUSTER_ID → відмова з іменами обох кластерів" do
        create(:tree, did: did, silicon_uid_hex: uid, cluster: cluster)

        expect { described_class.resolve!(uid_hex: uid, cluster_id: batch_cluster.id.to_s) }
          .to raise_error(described_class::PlacementError,
                          /кластер у базі — «#{Regexp.escape(cluster.name)}».*CLUSTER_ID — «#{Regexp.escape(batch_cluster.name)}»/)
      end

      it "відмова за кластером паспорта legacy-дерева не прив'язує" do
        legacy = create(:tree, did: did, silicon_uid_hex: nil, cluster: cluster)

        expect { described_class.resolve!(uid_hex: uid, cluster_id: batch_cluster.id) }
          .to raise_error(described_class::PlacementError)
        expect(legacy.reload.silicon_uid_hex).to be_nil
      end

      # Ключів порода не стосується, а форма в полі її уточнює: відмова спиняла б законну
      # перепрошивку кожного такого дерева партії.
      it "інша порода партії провіжну не спиняє й породи рядка не міняє" do
        tree = create(:tree, did: did, silicon_uid_hex: uid, cluster: cluster, tree_family: family)

        expect(described_class.resolve!(uid_hex: uid, cluster_id: cluster.id, tree_family_id: create(:tree_family).id)).to eq(tree)
        expect(tree.reload.tree_family).to eq(family)
      end

      it "кластера з CLUSTER_ID не існує → теж відмова" do
        create(:tree, did: did, silicon_uid_hex: uid, cluster: cluster)

        expect { described_class.resolve!(uid_hex: uid, cluster_id: "0") }
          .to raise_error(described_class::PlacementError, /немає такого/)
      end

      it "той самий кластер → re-flash як був" do
        tree = create(:tree, did: did, silicon_uid_hex: uid, cluster: cluster)

        expect(described_class.resolve!(uid_hex: uid, cluster_id: cluster.id.to_s)).to eq(tree)
      end

      # Виходу з цих станів немає, а сторож тиші й здоров'я кластера читають лише active.
      %i[removed deceased].each do |status|
        it "#{status}-дерево → відмова й без env" do
          create(:tree, did: did, silicon_uid_hex: uid, status: status)

          expect { described_class.resolve!(uid_hex: uid) }.to raise_error(described_class::PlacementError, /#{status}/)
        end
      end

      it "чужий чип лишається колізією, хоч би що казав env" do
        create(:tree, did: did, silicon_uid_hex: "AAAAAAAABBBBBBBBCCCCCCCC", cluster: cluster)

        expect { described_class.resolve!(uid_hex: uid, cluster_id: batch_cluster.id) }
          .to raise_error(described_class::CollisionError)
      end
    end

    it "нормалізує вхідний uid (регістр/краї) перед усіма долями" do
      tree = described_class.resolve!(uid_hex: " 0039002f3138511538323634\n",
                                      cluster_id: cluster.id, tree_family_id: family.id)
      expect(tree.silicon_uid_hex).to eq(uid)
    end
  end
end
