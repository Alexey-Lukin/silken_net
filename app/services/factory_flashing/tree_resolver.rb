# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [FW.54/SEC.3] UID → DID → Tree: one-pass прив'язка кремнію до identity.
#
# Вхід — 24-hex кремнієвий UID (три %08X-слова, порядок регістрів);
# `SilkenNet::DidDerivation.wire_did_from_uid_hex` дає канонічний
# `trees.did`. Чотири долі:
#   • дерева нема → create! — потрібні cluster_id + tree_family_id
#     (family = NOT NULL у БД; без cluster `OtaSealKeyService.public_key_hex_for`
#     впаде на ключі печатки OTA). Координати лишаються польовому register-ритуалу.
#   • є, паспорт порожній → bind: legacy-дерево всиновлює свій чип.
#   • є, паспорт == uid → re-flash того самого чипа (ідемпотентний no-op).
#   • є, паспорт інший → CollisionError: birthday-колізія 32-біт DID або
#     чужа плата на джизі — юніт у quarantine (03_01 §7), жодних записів.
#
# Наявне дерево несе власне розміщення, і ключі сесія бере з нього (KEYB · KPUB · приплив
# OTA — від кластера РЯДКА), тож розбіжність із CLUSTER_ID чи TREE_FAMILY_ID, як і зняте
# дерево, — відмова (.guard_reprovision!), а не мовчазний вибір.
module FactoryFlashing
  class TreeResolver
    class CollisionError < StandardError; end
    class MissingAttributesError < StandardError; end
    class PlacementError < StandardError; end

    def self.resolve!(uid_hex:, cluster_id: nil, tree_family_id: nil)
      uid = uid_hex.to_s.strip.upcase
      did = SilkenNet::DidDerivation.wire_did_from_uid_hex(uid)
      tree = Tree.find_by(did: did)

      if tree.nil?
        if cluster_id.blank? || tree_family_id.blank?
          raise MissingAttributesError,
                "Tree #{did} не існує — для створення потрібні CLUSTER_ID і TREE_FAMILY_ID " \
                "(tree_family = NOT NULL; без cluster не деривується ключ печатки OTA, FW.23)"
        end
        return Tree.create!(did: did, silicon_uid_hex: uid,
                            cluster_id: cluster_id, tree_family_id: tree_family_id)
      end

      if tree.silicon_uid_hex.present? && tree.silicon_uid_hex != uid
        raise CollisionError,
              "DID #{did}: у БД чип #{tree.silicon_uid_hex}, на джизі #{uid} — " \
              "birthday-колізія DID або чужа плата; юніт у quarantine (03_01 §7)"
      end

      guard_reprovision!(tree, cluster_id: cluster_id, tree_family_id: tree_family_id)
      tree.update!(silicon_uid_hex: uid) if tree.silicon_uid_hex.nil?
      tree
    end

    # Наявний пристрій — дерево або Королева (її KEYL теж KEYB кластера). Без env re-flash як був.
    def self.guard_reprovision!(device, cluster_id: nil, tree_family_id: nil)
      name = ->(record, id = record&.id) { "«#{record&.name || 'немає такого'}» (##{id})" }

      if device.is_a?(Tree) && (device.removed? || device.deceased?)
        raise PlacementError,
              "#{device.did} — #{device.status}: виходу з цього стану немає, і мовчання такого вузла не " \
              "помітить ніхто. DID виводиться з UID чипа, тож для лісу потрібна інша плата"
      end

      if cluster_id.present? && (wanted = Cluster.find_by(id: cluster_id)) != device.cluster
        raise PlacementError,
              "#{device.display_identifier}: кластер у базі — #{name[device.cluster]}, а CLUSTER_ID — " \
              "#{name[wanted, cluster_id]}. Ключі (KEYB · KPUB) пішли б від кластера з бази, а між " \
              "кластерами пристрій не переноситься (04_01 §10)"
      end
      return unless device.is_a?(Tree)

      if tree_family_id.present? && (wanted = TreeFamily.find_by(id: tree_family_id)) != device.tree_family
        raise PlacementError,
              "#{device.did}: порода в базі — #{name[device.tree_family]}, а TREE_FAMILY_ID — " \
              "#{name[wanted, tree_family_id]}. Прошивка породи рядка не міняє"
      end
    end
  end
end
