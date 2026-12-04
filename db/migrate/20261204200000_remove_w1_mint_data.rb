# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# ⚖️ [DOC-T.131 · W1] «П4 — W1» (`01_03 §4`, founder 2026-12-04), Q1 «Одною міграцією» (лінія W5:
# «те, що читає мінт, — до W1, позначене мертвим»; W1 настав) і Q2 «Гаманець геть». Зносяться дані,
# чиїм єдиним читачем чи писачем був Polygon-мінт SCC, знятий тим самим комітом:
#   · таблиця `blockchain_transactions` (RANGE за `created_at`: батьківська + `_default` +
#     `y2026m08…m11`, 10 партиційованих індексів, 3 вихідні FK) — рядки мінту, спалення,
#     `usdc`/`cusd`/`celo`/`solana`/`forest_coin` і `sourceable_type`; писач — `BlockchainMintingService`;
#   · таблиця `telemetry_archive_batches` — архів-батч грошового lineage (W5 Р2: «архів-батч і пускач
#     money-tx ідуть із W1»);
#   · таблиця `wallets` (Q2) разом із CHECK `wallets_balance_invariants`, що йде з таблицею;
#   · `organizations.crypto_public_address` (+ унікальний індекс) і `organizations.hadron_kyc_status` —
#     адреса бенефіціара custodial-мінту та її KYC-статус (рантайм-писача `approved` не було з W5);
#   · `trees.peaq_did_compromised` (W5: читав лише мінт-гард);
#   · колонки PATH 1 на `telemetry_logs` — `verified_by_iotex`, `zk_proof_ref`, `chainlink_request_id`,
#     `oracle_status` — і штамп архів-батчу `merkle_leaf` (E.60, не PATH 1), разом із пʼятьма
#     партиційованими індексами (ARCH.53: PATH 1 мертвий із W5; seal-guard `merkle_leaf` стеріг уже
#     стемпнуті рядки «до W1»);
#   · `tree_families.carbon_sequestration_coefficient` (Q2: вага зарахування балів у гаманець).
# ⛔ ЛИШАЮТЬСЯ: `telemetry_logs.growth_points` і `leaf_version`/`raw_record`/`ema_delta_t_s`/
# `qatt_envelope_sha256` (Б4 + лист якоря v2, CHECK `telemetry_logs_leaf_version_shape` недоторканий),
# `ethereum_anchors`. CHECK-обмежень, що називали б колонки, зняті з `organizations`/`trees`/
# `tree_families`/`telemetry_logs`, немає (греп `structure.sql` 2026-12-04) — `DROP COLUMN` не зносить
# чужого CHECK (backend #Remove a column).
#
# Порядок FK: `blockchain_transactions` посилається на `wallets`, `telemetry_archive_batches` і
# `clusters`, тож іде першою; `wallets` → `trees`/`organizations` — після неї. Партиції Postgres зносить
# разом із батьківською таблицею, індекси колонок — разом із колонками.
#
# `safety_assured` — та сама названа підстава, що в `RemoveW5VendorColumns` / `RemoveW3Insurance` /
# `RemoveW2TreeStatusChangedAt`: двокроковий танець стереже rolling-деплой із ЖИВИМИ даними, а canopy —
# у Фазі ∅ (`terraform/posture.auto.tfvars`) і на підйомі її ПЕРЕЗАСІВАЮТЬ (`db:prepare` на свіжій базі
# вантажить `structure.sql`, тож там ця міграція не виконається взагалі); production не деплоївся.
# Біжить лише на dev-базах.
#
# Ціна даних: транзакції, гаманці, архів-батчі, адреси й KYC-статуси в базі, що проганяє `up`, не
# повертаються. Висячі рядки `audit_logs` з `auditable_type = 'BlockchainTransaction'` лишаються — їх
# ніхто не вантажить (`.auditable`), а ланцюг хешів їх потребує. Рядки `SystemParameter` W1 — ДАНІ, тож
# не тут: сіди їх більше не створюють, наявні інертні (читача немає).
#
# Відкат: образ, старіший за зріз W1, після `up` ламається — `Tree after_create :build_default_wallet`
# пише `wallets` на КОЖНОМУ створенні дерева, інтейк зараховує бали в гаманець, `Organization` валідує
# адресу. Старі джоби мінту в Redis новий образ не знає — черги `web3_critical`/`web3`/`web3_emission`
# чистить `06_01 §DEPLOY-DAY` до старту job-ролі. `down` повертає схему ПОРОЖНЬОЮ: колонки — DSL-ом
# (дописуються в кінець таблиць, тож порядок колонок у дампі інший за анкер), таблиці, партиції,
# індекси й FK — дослівним DDL з анкера `structure.sql` (той самий стан каталогу, зокрема
# `blockchain_transactions_default` без власного PK, як в анкері); даних не повертає.
# ⚠️ Стеля `down`: індекси `ON ONLY telemetry_logs` дістають дочірні лише в партиціях анкера
# (`_default`, `y2026m08…m11`). Партиція, яку `PartitionMaintenanceWorker` створив пізніше
# (`y2026m12…`), лишить батьківський індекс INVALID, доки дочірній не створити й не приєднати
# руками (`CREATE INDEX … ON <партиція>` + `ALTER INDEX … ATTACH PARTITION`). Біжить лише на dev,
# тож циклу по `pg_inherits` тут свідомо немає.
class RemoveW1MintData < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      drop_table :blockchain_transactions
      drop_table :telemetry_archive_batches
      drop_table :wallets
      remove_column :organizations, :crypto_public_address
      remove_column :organizations, :hadron_kyc_status
      remove_column :trees, :peaq_did_compromised
      remove_column :tree_families, :carbon_sequestration_coefficient
      remove_column :telemetry_logs, :verified_by_iotex
      remove_column :telemetry_logs, :zk_proof_ref
      remove_column :telemetry_logs, :chainlink_request_id
      remove_column :telemetry_logs, :oracle_status
      remove_column :telemetry_logs, :merkle_leaf
    end
  end

  def down
    safety_assured do
      add_column :organizations, :crypto_public_address, :string
      add_column :organizations, :hadron_kyc_status, :string, default: "pending", null: false
      add_column :trees, :peaq_did_compromised, :boolean, default: false, null: false
      add_column :tree_families, :carbon_sequestration_coefficient, :float, default: 1.0, null: false
      add_column :telemetry_logs, :verified_by_iotex, :boolean, default: false, null: false
      add_column :telemetry_logs, :zk_proof_ref, :string
      add_column :telemetry_logs, :chainlink_request_id, :string
      add_column :telemetry_logs, :oracle_status, :string, default: "pending"
      add_column :telemetry_logs, :merkle_leaf, :string, limit: 64
      execute DOWN_DDL
    end
  end

  # Дослівний DDL анкера (`db/structure.sql` на 74aea4987) для знятих таблиць, партицій, індексів і FK.
  DOWN_DDL = <<~'SQL'
    CREATE TABLE public.blockchain_transactions (
        id bigint NOT NULL,
        wallet_id bigint,
        amount numeric(24,6),
        token_type integer,
        status integer,
        tx_hash character varying,
        notes text,
        created_at timestamp(6) without time zone NOT NULL,
        updated_at timestamp(6) without time zone NOT NULL,
        to_address character varying,
        error_message text,
        sourceable_id bigint,
        sourceable_type character varying,
        cluster_id bigint,
        locked_points bigint,
        gas_price numeric,
        gas_used numeric,
        cumulative_gas_cost numeric,
        block_number bigint,
        nonce bigint,
        sent_at timestamp(6) without time zone,
        confirmed_at timestamp(6) without time zone,
        chainlink_request_id character varying,
        zk_proof_ref character varying,
        blockchain_network character varying DEFAULT 'evm'::character varying,
        reward_date date,
        telemetry_window_from_at timestamp without time zone,
        telemetry_window_from_id bigint,
        telemetry_window_to_at timestamp without time zone,
        telemetry_window_to_id bigint,
        telemetry_merkle_root character varying(64),
        telemetry_lineage_version integer,
        archive_batch_id bigint,
        direction character varying DEFAULT 'mint'::character varying NOT NULL
    )
    PARTITION BY RANGE (created_at);

    CREATE SEQUENCE public.blockchain_transactions_id_seq
        START WITH 1
        INCREMENT BY 1
        NO MINVALUE
        NO MAXVALUE
        CACHE 1;

    ALTER SEQUENCE public.blockchain_transactions_id_seq OWNED BY public.blockchain_transactions.id;

    CREATE TABLE public.blockchain_transactions_default (
        id bigint DEFAULT nextval('public.blockchain_transactions_id_seq'::regclass) NOT NULL,
        wallet_id bigint,
        amount numeric(24,6),
        token_type integer,
        status integer,
        tx_hash character varying,
        notes text,
        created_at timestamp(6) without time zone NOT NULL,
        updated_at timestamp(6) without time zone NOT NULL,
        to_address character varying,
        error_message text,
        sourceable_id bigint,
        sourceable_type character varying,
        cluster_id bigint,
        locked_points bigint,
        gas_price numeric,
        gas_used numeric,
        cumulative_gas_cost numeric,
        block_number bigint,
        nonce bigint,
        sent_at timestamp(6) without time zone,
        confirmed_at timestamp(6) without time zone,
        chainlink_request_id character varying,
        zk_proof_ref character varying,
        blockchain_network character varying DEFAULT 'evm'::character varying,
        reward_date date,
        telemetry_window_from_at timestamp without time zone,
        telemetry_window_from_id bigint,
        telemetry_window_to_at timestamp without time zone,
        telemetry_window_to_id bigint,
        telemetry_merkle_root character varying(64),
        telemetry_lineage_version integer,
        archive_batch_id bigint,
        direction character varying DEFAULT 'mint'::character varying NOT NULL
    );

    CREATE TABLE public.blockchain_transactions_y2026m08 (
        id bigint DEFAULT nextval('public.blockchain_transactions_id_seq'::regclass) NOT NULL,
        wallet_id bigint,
        amount numeric(24,6),
        token_type integer,
        status integer,
        tx_hash character varying,
        notes text,
        created_at timestamp(6) without time zone NOT NULL,
        updated_at timestamp(6) without time zone NOT NULL,
        to_address character varying,
        error_message text,
        sourceable_id bigint,
        sourceable_type character varying,
        cluster_id bigint,
        locked_points bigint,
        gas_price numeric,
        gas_used numeric,
        cumulative_gas_cost numeric,
        block_number bigint,
        nonce bigint,
        sent_at timestamp(6) without time zone,
        confirmed_at timestamp(6) without time zone,
        chainlink_request_id character varying,
        zk_proof_ref character varying,
        blockchain_network character varying DEFAULT 'evm'::character varying,
        reward_date date,
        telemetry_window_from_at timestamp without time zone,
        telemetry_window_from_id bigint,
        telemetry_window_to_at timestamp without time zone,
        telemetry_window_to_id bigint,
        telemetry_merkle_root character varying(64),
        telemetry_lineage_version integer,
        archive_batch_id bigint,
        direction character varying DEFAULT 'mint'::character varying NOT NULL
    );

    CREATE TABLE public.blockchain_transactions_y2026m09 (
        id bigint DEFAULT nextval('public.blockchain_transactions_id_seq'::regclass) NOT NULL,
        wallet_id bigint,
        amount numeric(24,6),
        token_type integer,
        status integer,
        tx_hash character varying,
        notes text,
        created_at timestamp(6) without time zone NOT NULL,
        updated_at timestamp(6) without time zone NOT NULL,
        to_address character varying,
        error_message text,
        sourceable_id bigint,
        sourceable_type character varying,
        cluster_id bigint,
        locked_points bigint,
        gas_price numeric,
        gas_used numeric,
        cumulative_gas_cost numeric,
        block_number bigint,
        nonce bigint,
        sent_at timestamp(6) without time zone,
        confirmed_at timestamp(6) without time zone,
        chainlink_request_id character varying,
        zk_proof_ref character varying,
        blockchain_network character varying DEFAULT 'evm'::character varying,
        reward_date date,
        telemetry_window_from_at timestamp without time zone,
        telemetry_window_from_id bigint,
        telemetry_window_to_at timestamp without time zone,
        telemetry_window_to_id bigint,
        telemetry_merkle_root character varying(64),
        telemetry_lineage_version integer,
        archive_batch_id bigint,
        direction character varying DEFAULT 'mint'::character varying NOT NULL
    );

    CREATE TABLE public.blockchain_transactions_y2026m10 (
        id bigint DEFAULT nextval('public.blockchain_transactions_id_seq'::regclass) NOT NULL,
        wallet_id bigint,
        amount numeric(24,6),
        token_type integer,
        status integer,
        tx_hash character varying,
        notes text,
        created_at timestamp(6) without time zone NOT NULL,
        updated_at timestamp(6) without time zone NOT NULL,
        to_address character varying,
        error_message text,
        sourceable_id bigint,
        sourceable_type character varying,
        cluster_id bigint,
        locked_points bigint,
        gas_price numeric,
        gas_used numeric,
        cumulative_gas_cost numeric,
        block_number bigint,
        nonce bigint,
        sent_at timestamp(6) without time zone,
        confirmed_at timestamp(6) without time zone,
        chainlink_request_id character varying,
        zk_proof_ref character varying,
        blockchain_network character varying DEFAULT 'evm'::character varying,
        reward_date date,
        telemetry_window_from_at timestamp without time zone,
        telemetry_window_from_id bigint,
        telemetry_window_to_at timestamp without time zone,
        telemetry_window_to_id bigint,
        telemetry_merkle_root character varying(64),
        telemetry_lineage_version integer,
        archive_batch_id bigint,
        direction character varying DEFAULT 'mint'::character varying NOT NULL
    );

    CREATE TABLE public.blockchain_transactions_y2026m11 (
        id bigint DEFAULT nextval('public.blockchain_transactions_id_seq'::regclass) NOT NULL,
        wallet_id bigint,
        amount numeric(24,6),
        token_type integer,
        status integer,
        tx_hash character varying,
        notes text,
        created_at timestamp(6) without time zone NOT NULL,
        updated_at timestamp(6) without time zone NOT NULL,
        to_address character varying,
        error_message text,
        sourceable_id bigint,
        sourceable_type character varying,
        cluster_id bigint,
        locked_points bigint,
        gas_price numeric,
        gas_used numeric,
        cumulative_gas_cost numeric,
        block_number bigint,
        nonce bigint,
        sent_at timestamp(6) without time zone,
        confirmed_at timestamp(6) without time zone,
        chainlink_request_id character varying,
        zk_proof_ref character varying,
        blockchain_network character varying DEFAULT 'evm'::character varying,
        reward_date date,
        telemetry_window_from_at timestamp without time zone,
        telemetry_window_from_id bigint,
        telemetry_window_to_at timestamp without time zone,
        telemetry_window_to_id bigint,
        telemetry_merkle_root character varying(64),
        telemetry_lineage_version integer,
        archive_batch_id bigint,
        direction character varying DEFAULT 'mint'::character varying NOT NULL
    );

    CREATE TABLE public.telemetry_archive_batches (
        id bigint NOT NULL,
        archive_root character varying(64),
        token_type integer NOT NULL,
        status integer DEFAULT 0 NOT NULL,
        leaf_count integer DEFAULT 0 NOT NULL,
        tx_count integer DEFAULT 0 NOT NULL,
        tx_ids jsonb,
        txs_created_from timestamp(6) without time zone,
        txs_created_to timestamp(6) without time zone,
        ipfs_cid character varying,
        tax_rate_applied numeric,
        error_message character varying(500),
        created_at timestamp(6) without time zone NOT NULL,
        updated_at timestamp(6) without time zone NOT NULL
    );

    CREATE SEQUENCE public.telemetry_archive_batches_id_seq
        START WITH 1
        INCREMENT BY 1
        NO MINVALUE
        NO MAXVALUE
        CACHE 1;

    ALTER SEQUENCE public.telemetry_archive_batches_id_seq OWNED BY public.telemetry_archive_batches.id;

    CREATE TABLE public.wallets (
        id bigint NOT NULL,
        tree_id bigint NOT NULL,
        balance numeric(24,6) DEFAULT 0.0 NOT NULL,
        crypto_public_address character varying,
        created_at timestamp(6) without time zone NOT NULL,
        updated_at timestamp(6) without time zone NOT NULL,
        organization_id bigint,
        locked_balance numeric(24,6) DEFAULT 0.0 NOT NULL,
        hadron_kyc_status character varying DEFAULT 'pending'::character varying,
        lineage_cursor_at timestamp without time zone,
        lineage_cursor_log_id bigint,
        credit_allowance_points numeric(24,6),
        credit_allowance_at timestamp(6) without time zone,
        CONSTRAINT wallets_balance_invariants CHECK (((balance >= (0)::numeric) AND (locked_balance >= (0)::numeric) AND (locked_balance <= balance)))
    );

    CREATE SEQUENCE public.wallets_id_seq
        START WITH 1
        INCREMENT BY 1
        NO MINVALUE
        NO MAXVALUE
        CACHE 1;

    ALTER SEQUENCE public.wallets_id_seq OWNED BY public.wallets.id;

    ALTER TABLE ONLY public.blockchain_transactions ATTACH PARTITION public.blockchain_transactions_default DEFAULT;

    ALTER TABLE ONLY public.blockchain_transactions ATTACH PARTITION public.blockchain_transactions_y2026m08 FOR VALUES FROM ('2026-08-01 00:00:00') TO ('2026-09-01 00:00:00');

    ALTER TABLE ONLY public.blockchain_transactions ATTACH PARTITION public.blockchain_transactions_y2026m09 FOR VALUES FROM ('2026-09-01 00:00:00') TO ('2026-10-01 00:00:00');

    ALTER TABLE ONLY public.blockchain_transactions ATTACH PARTITION public.blockchain_transactions_y2026m10 FOR VALUES FROM ('2026-10-01 00:00:00') TO ('2026-11-01 00:00:00');

    ALTER TABLE ONLY public.blockchain_transactions ATTACH PARTITION public.blockchain_transactions_y2026m11 FOR VALUES FROM ('2026-11-01 00:00:00') TO ('2026-12-01 00:00:00');

    ALTER TABLE ONLY public.blockchain_transactions ALTER COLUMN id SET DEFAULT nextval('public.blockchain_transactions_id_seq'::regclass);

    ALTER TABLE ONLY public.telemetry_archive_batches ALTER COLUMN id SET DEFAULT nextval('public.telemetry_archive_batches_id_seq'::regclass);

    ALTER TABLE ONLY public.wallets ALTER COLUMN id SET DEFAULT nextval('public.wallets_id_seq'::regclass);

    ALTER TABLE ONLY public.blockchain_transactions
        ADD CONSTRAINT blockchain_transactions_pkey PRIMARY KEY (id, created_at);

    ALTER TABLE ONLY public.blockchain_transactions_y2026m08
        ADD CONSTRAINT blockchain_transactions_y2026m08_pkey PRIMARY KEY (id, created_at);

    ALTER TABLE ONLY public.blockchain_transactions_y2026m09
        ADD CONSTRAINT blockchain_transactions_y2026m09_pkey PRIMARY KEY (id, created_at);

    ALTER TABLE ONLY public.blockchain_transactions_y2026m10
        ADD CONSTRAINT blockchain_transactions_y2026m10_pkey PRIMARY KEY (id, created_at);

    ALTER TABLE ONLY public.blockchain_transactions_y2026m11
        ADD CONSTRAINT blockchain_transactions_y2026m11_pkey PRIMARY KEY (id, created_at);

    ALTER TABLE ONLY public.telemetry_archive_batches
        ADD CONSTRAINT telemetry_archive_batches_pkey PRIMARY KEY (id);

    ALTER TABLE ONLY public.wallets
        ADD CONSTRAINT wallets_pkey PRIMARY KEY (id);

    CREATE INDEX index_blockchain_transactions_on_sourceable ON ONLY public.blockchain_transactions USING btree (sourceable_type, sourceable_id);

    CREATE INDEX blockchain_transactions_defau_sourceable_type_sourceable_id_idx ON public.blockchain_transactions_default USING btree (sourceable_type, sourceable_id);

    CREATE INDEX index_blockchain_transactions_on_archive_batch_id ON ONLY public.blockchain_transactions USING btree (archive_batch_id);

    CREATE INDEX blockchain_transactions_default_archive_batch_id_idx ON public.blockchain_transactions_default USING btree (archive_batch_id);

    CREATE INDEX index_blockchain_transactions_on_block_number ON ONLY public.blockchain_transactions USING btree (block_number);

    CREATE INDEX blockchain_transactions_default_block_number_idx ON public.blockchain_transactions_default USING btree (block_number);

    CREATE INDEX index_blockchain_transactions_on_chainlink_request_id ON ONLY public.blockchain_transactions USING btree (chainlink_request_id);

    CREATE INDEX blockchain_transactions_default_chainlink_request_id_idx ON public.blockchain_transactions_default USING btree (chainlink_request_id);

    CREATE INDEX index_blockchain_transactions_on_cluster_id ON ONLY public.blockchain_transactions USING btree (cluster_id);

    CREATE INDEX blockchain_transactions_default_cluster_id_idx ON public.blockchain_transactions_default USING btree (cluster_id);

    CREATE INDEX index_blockchain_transactions_on_confirmed_at ON ONLY public.blockchain_transactions USING btree (confirmed_at);

    CREATE INDEX blockchain_transactions_default_confirmed_at_idx ON public.blockchain_transactions_default USING btree (confirmed_at);

    CREATE INDEX index_blockchain_transactions_in_flight ON ONLY public.blockchain_transactions USING btree (status, created_at) WHERE (status = ANY (ARRAY[0, 1]));

    CREATE INDEX blockchain_transactions_default_status_created_at_idx ON public.blockchain_transactions_default USING btree (status, created_at) WHERE (status = ANY (ARRAY[0, 1]));

    CREATE INDEX index_blockchain_transactions_on_tx_hash ON ONLY public.blockchain_transactions USING btree (tx_hash) WHERE (tx_hash IS NOT NULL);

    CREATE INDEX blockchain_transactions_default_tx_hash_idx ON public.blockchain_transactions_default USING btree (tx_hash) WHERE (tx_hash IS NOT NULL);

    CREATE INDEX index_blockchain_transactions_on_wallet_id ON ONLY public.blockchain_transactions USING btree (wallet_id);

    CREATE INDEX blockchain_transactions_default_wallet_id_idx ON public.blockchain_transactions_default USING btree (wallet_id);

    CREATE INDEX index_blockchain_transactions_on_wallet_id_and_status ON ONLY public.blockchain_transactions USING btree (wallet_id, status);

    CREATE INDEX blockchain_transactions_default_wallet_id_status_idx ON public.blockchain_transactions_default USING btree (wallet_id, status);

    CREATE INDEX blockchain_transactions_y2026_sourceable_type_sourceable_i_idx1 ON public.blockchain_transactions_y2026m10 USING btree (sourceable_type, sourceable_id);

    CREATE INDEX blockchain_transactions_y2026_sourceable_type_sourceable_i_idx2 ON public.blockchain_transactions_y2026m08 USING btree (sourceable_type, sourceable_id);

    CREATE INDEX blockchain_transactions_y2026_sourceable_type_sourceable_i_idx3 ON public.blockchain_transactions_y2026m11 USING btree (sourceable_type, sourceable_id);

    CREATE INDEX blockchain_transactions_y2026_sourceable_type_sourceable_id_idx ON public.blockchain_transactions_y2026m09 USING btree (sourceable_type, sourceable_id);

    CREATE INDEX blockchain_transactions_y2026m08_archive_batch_id_idx ON public.blockchain_transactions_y2026m08 USING btree (archive_batch_id);

    CREATE INDEX blockchain_transactions_y2026m08_block_number_idx ON public.blockchain_transactions_y2026m08 USING btree (block_number);

    CREATE INDEX blockchain_transactions_y2026m08_chainlink_request_id_idx ON public.blockchain_transactions_y2026m08 USING btree (chainlink_request_id);

    CREATE INDEX blockchain_transactions_y2026m08_cluster_id_idx ON public.blockchain_transactions_y2026m08 USING btree (cluster_id);

    CREATE INDEX blockchain_transactions_y2026m08_confirmed_at_idx ON public.blockchain_transactions_y2026m08 USING btree (confirmed_at);

    CREATE INDEX blockchain_transactions_y2026m08_status_created_at_idx ON public.blockchain_transactions_y2026m08 USING btree (status, created_at) WHERE (status = ANY (ARRAY[0, 1]));

    CREATE INDEX blockchain_transactions_y2026m08_tx_hash_idx ON public.blockchain_transactions_y2026m08 USING btree (tx_hash) WHERE (tx_hash IS NOT NULL);

    CREATE INDEX blockchain_transactions_y2026m08_wallet_id_idx ON public.blockchain_transactions_y2026m08 USING btree (wallet_id);

    CREATE INDEX blockchain_transactions_y2026m08_wallet_id_status_idx ON public.blockchain_transactions_y2026m08 USING btree (wallet_id, status);

    CREATE INDEX blockchain_transactions_y2026m09_archive_batch_id_idx ON public.blockchain_transactions_y2026m09 USING btree (archive_batch_id);

    CREATE INDEX blockchain_transactions_y2026m09_block_number_idx ON public.blockchain_transactions_y2026m09 USING btree (block_number);

    CREATE INDEX blockchain_transactions_y2026m09_chainlink_request_id_idx ON public.blockchain_transactions_y2026m09 USING btree (chainlink_request_id);

    CREATE INDEX blockchain_transactions_y2026m09_cluster_id_idx ON public.blockchain_transactions_y2026m09 USING btree (cluster_id);

    CREATE INDEX blockchain_transactions_y2026m09_confirmed_at_idx ON public.blockchain_transactions_y2026m09 USING btree (confirmed_at);

    CREATE INDEX blockchain_transactions_y2026m09_status_created_at_idx ON public.blockchain_transactions_y2026m09 USING btree (status, created_at) WHERE (status = ANY (ARRAY[0, 1]));

    CREATE INDEX blockchain_transactions_y2026m09_tx_hash_idx ON public.blockchain_transactions_y2026m09 USING btree (tx_hash) WHERE (tx_hash IS NOT NULL);

    CREATE INDEX blockchain_transactions_y2026m09_wallet_id_idx ON public.blockchain_transactions_y2026m09 USING btree (wallet_id);

    CREATE INDEX blockchain_transactions_y2026m09_wallet_id_status_idx ON public.blockchain_transactions_y2026m09 USING btree (wallet_id, status);

    CREATE INDEX blockchain_transactions_y2026m10_archive_batch_id_idx ON public.blockchain_transactions_y2026m10 USING btree (archive_batch_id);

    CREATE INDEX blockchain_transactions_y2026m10_block_number_idx ON public.blockchain_transactions_y2026m10 USING btree (block_number);

    CREATE INDEX blockchain_transactions_y2026m10_chainlink_request_id_idx ON public.blockchain_transactions_y2026m10 USING btree (chainlink_request_id);

    CREATE INDEX blockchain_transactions_y2026m10_cluster_id_idx ON public.blockchain_transactions_y2026m10 USING btree (cluster_id);

    CREATE INDEX blockchain_transactions_y2026m10_confirmed_at_idx ON public.blockchain_transactions_y2026m10 USING btree (confirmed_at);

    CREATE INDEX blockchain_transactions_y2026m10_status_created_at_idx ON public.blockchain_transactions_y2026m10 USING btree (status, created_at) WHERE (status = ANY (ARRAY[0, 1]));

    CREATE INDEX blockchain_transactions_y2026m10_tx_hash_idx ON public.blockchain_transactions_y2026m10 USING btree (tx_hash) WHERE (tx_hash IS NOT NULL);

    CREATE INDEX blockchain_transactions_y2026m10_wallet_id_idx ON public.blockchain_transactions_y2026m10 USING btree (wallet_id);

    CREATE INDEX blockchain_transactions_y2026m10_wallet_id_status_idx ON public.blockchain_transactions_y2026m10 USING btree (wallet_id, status);

    CREATE INDEX blockchain_transactions_y2026m11_archive_batch_id_idx ON public.blockchain_transactions_y2026m11 USING btree (archive_batch_id);

    CREATE INDEX blockchain_transactions_y2026m11_block_number_idx ON public.blockchain_transactions_y2026m11 USING btree (block_number);

    CREATE INDEX blockchain_transactions_y2026m11_chainlink_request_id_idx ON public.blockchain_transactions_y2026m11 USING btree (chainlink_request_id);

    CREATE INDEX blockchain_transactions_y2026m11_cluster_id_idx ON public.blockchain_transactions_y2026m11 USING btree (cluster_id);

    CREATE INDEX blockchain_transactions_y2026m11_confirmed_at_idx ON public.blockchain_transactions_y2026m11 USING btree (confirmed_at);

    CREATE INDEX blockchain_transactions_y2026m11_status_created_at_idx ON public.blockchain_transactions_y2026m11 USING btree (status, created_at) WHERE (status = ANY (ARRAY[0, 1]));

    CREATE INDEX blockchain_transactions_y2026m11_tx_hash_idx ON public.blockchain_transactions_y2026m11 USING btree (tx_hash) WHERE (tx_hash IS NOT NULL);

    CREATE INDEX blockchain_transactions_y2026m11_wallet_id_idx ON public.blockchain_transactions_y2026m11 USING btree (wallet_id);

    CREATE INDEX blockchain_transactions_y2026m11_wallet_id_status_idx ON public.blockchain_transactions_y2026m11 USING btree (wallet_id, status);

    CREATE INDEX idx_telemetry_logs_merkle_leaf_stamped ON ONLY public.telemetry_logs USING btree (merkle_leaf, created_at) WHERE (merkle_leaf IS NOT NULL);

    CREATE INDEX idx_telemetry_logs_oracle_dispatched ON ONLY public.telemetry_logs USING btree (oracle_status) WHERE ((oracle_status)::text = 'dispatched'::text);

    CREATE INDEX idx_telemetry_logs_oracle_failed ON ONLY public.telemetry_logs USING btree (oracle_status) WHERE ((oracle_status)::text = 'failed'::text);

    CREATE INDEX idx_telemetry_logs_oracle_fulfilled ON ONLY public.telemetry_logs USING btree (oracle_status) WHERE ((oracle_status)::text = 'fulfilled'::text);

    CREATE INDEX index_archive_batches_on_status_updated ON public.telemetry_archive_batches USING btree (status, updated_at);

    CREATE UNIQUE INDEX index_archive_batches_root_token_unique ON public.telemetry_archive_batches USING btree (archive_root, token_type) WHERE (archive_root IS NOT NULL);

    CREATE UNIQUE INDEX index_organizations_on_crypto_public_address ON public.organizations USING btree (crypto_public_address);

    CREATE INDEX index_telemetry_logs_on_chainlink_request_id ON ONLY public.telemetry_logs USING btree (chainlink_request_id);

    CREATE INDEX index_wallets_on_hadron_kyc_status ON public.wallets USING btree (hadron_kyc_status);

    CREATE INDEX index_wallets_on_organization_id ON public.wallets USING btree (organization_id);

    CREATE INDEX index_wallets_on_organization_id_and_balance ON public.wallets USING btree (organization_id, balance);

    CREATE UNIQUE INDEX index_wallets_on_tree_id ON public.wallets USING btree (tree_id);

    CREATE INDEX telemetry_logs_default_chainlink_request_id_idx ON public.telemetry_logs_default USING btree (chainlink_request_id);

    CREATE INDEX telemetry_logs_default_merkle_leaf_created_at_idx ON public.telemetry_logs_default USING btree (merkle_leaf, created_at) WHERE (merkle_leaf IS NOT NULL);

    CREATE INDEX telemetry_logs_default_oracle_status_idx ON public.telemetry_logs_default USING btree (oracle_status) WHERE ((oracle_status)::text = 'dispatched'::text);

    CREATE INDEX telemetry_logs_default_oracle_status_idx1 ON public.telemetry_logs_default USING btree (oracle_status) WHERE ((oracle_status)::text = 'fulfilled'::text);

    CREATE INDEX telemetry_logs_default_oracle_status_idx2 ON public.telemetry_logs_default USING btree (oracle_status) WHERE ((oracle_status)::text = 'failed'::text);

    CREATE INDEX telemetry_logs_y2026m08_chainlink_request_id_idx ON public.telemetry_logs_y2026m08 USING btree (chainlink_request_id);

    CREATE INDEX telemetry_logs_y2026m08_merkle_leaf_created_at_idx ON public.telemetry_logs_y2026m08 USING btree (merkle_leaf, created_at) WHERE (merkle_leaf IS NOT NULL);

    CREATE INDEX telemetry_logs_y2026m08_oracle_status_idx ON public.telemetry_logs_y2026m08 USING btree (oracle_status) WHERE ((oracle_status)::text = 'dispatched'::text);

    CREATE INDEX telemetry_logs_y2026m08_oracle_status_idx1 ON public.telemetry_logs_y2026m08 USING btree (oracle_status) WHERE ((oracle_status)::text = 'failed'::text);

    CREATE INDEX telemetry_logs_y2026m08_oracle_status_idx2 ON public.telemetry_logs_y2026m08 USING btree (oracle_status) WHERE ((oracle_status)::text = 'fulfilled'::text);

    CREATE INDEX telemetry_logs_y2026m09_chainlink_request_id_idx ON public.telemetry_logs_y2026m09 USING btree (chainlink_request_id);

    CREATE INDEX telemetry_logs_y2026m09_merkle_leaf_created_at_idx ON public.telemetry_logs_y2026m09 USING btree (merkle_leaf, created_at) WHERE (merkle_leaf IS NOT NULL);

    CREATE INDEX telemetry_logs_y2026m09_oracle_status_idx ON public.telemetry_logs_y2026m09 USING btree (oracle_status) WHERE ((oracle_status)::text = 'dispatched'::text);

    CREATE INDEX telemetry_logs_y2026m09_oracle_status_idx1 ON public.telemetry_logs_y2026m09 USING btree (oracle_status) WHERE ((oracle_status)::text = 'failed'::text);

    CREATE INDEX telemetry_logs_y2026m09_oracle_status_idx2 ON public.telemetry_logs_y2026m09 USING btree (oracle_status) WHERE ((oracle_status)::text = 'fulfilled'::text);

    CREATE INDEX telemetry_logs_y2026m10_chainlink_request_id_idx ON public.telemetry_logs_y2026m10 USING btree (chainlink_request_id);

    CREATE INDEX telemetry_logs_y2026m10_merkle_leaf_created_at_idx ON public.telemetry_logs_y2026m10 USING btree (merkle_leaf, created_at) WHERE (merkle_leaf IS NOT NULL);

    CREATE INDEX telemetry_logs_y2026m10_oracle_status_idx ON public.telemetry_logs_y2026m10 USING btree (oracle_status) WHERE ((oracle_status)::text = 'dispatched'::text);

    CREATE INDEX telemetry_logs_y2026m10_oracle_status_idx1 ON public.telemetry_logs_y2026m10 USING btree (oracle_status) WHERE ((oracle_status)::text = 'failed'::text);

    CREATE INDEX telemetry_logs_y2026m10_oracle_status_idx2 ON public.telemetry_logs_y2026m10 USING btree (oracle_status) WHERE ((oracle_status)::text = 'fulfilled'::text);

    CREATE INDEX telemetry_logs_y2026m11_chainlink_request_id_idx ON public.telemetry_logs_y2026m11 USING btree (chainlink_request_id);

    CREATE INDEX telemetry_logs_y2026m11_merkle_leaf_created_at_idx ON public.telemetry_logs_y2026m11 USING btree (merkle_leaf, created_at) WHERE (merkle_leaf IS NOT NULL);

    CREATE INDEX telemetry_logs_y2026m11_oracle_status_idx ON public.telemetry_logs_y2026m11 USING btree (oracle_status) WHERE ((oracle_status)::text = 'dispatched'::text);

    CREATE INDEX telemetry_logs_y2026m11_oracle_status_idx1 ON public.telemetry_logs_y2026m11 USING btree (oracle_status) WHERE ((oracle_status)::text = 'failed'::text);

    CREATE INDEX telemetry_logs_y2026m11_oracle_status_idx2 ON public.telemetry_logs_y2026m11 USING btree (oracle_status) WHERE ((oracle_status)::text = 'fulfilled'::text);

    ALTER INDEX public.index_blockchain_transactions_on_sourceable ATTACH PARTITION public.blockchain_transactions_defau_sourceable_type_sourceable_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_archive_batch_id ATTACH PARTITION public.blockchain_transactions_default_archive_batch_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_block_number ATTACH PARTITION public.blockchain_transactions_default_block_number_idx;

    ALTER INDEX public.index_blockchain_transactions_on_chainlink_request_id ATTACH PARTITION public.blockchain_transactions_default_chainlink_request_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_cluster_id ATTACH PARTITION public.blockchain_transactions_default_cluster_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_confirmed_at ATTACH PARTITION public.blockchain_transactions_default_confirmed_at_idx;

    ALTER INDEX public.index_blockchain_transactions_in_flight ATTACH PARTITION public.blockchain_transactions_default_status_created_at_idx;

    ALTER INDEX public.index_blockchain_transactions_on_tx_hash ATTACH PARTITION public.blockchain_transactions_default_tx_hash_idx;

    ALTER INDEX public.index_blockchain_transactions_on_wallet_id ATTACH PARTITION public.blockchain_transactions_default_wallet_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_wallet_id_and_status ATTACH PARTITION public.blockchain_transactions_default_wallet_id_status_idx;

    ALTER INDEX public.index_blockchain_transactions_on_sourceable ATTACH PARTITION public.blockchain_transactions_y2026_sourceable_type_sourceable_i_idx1;

    ALTER INDEX public.index_blockchain_transactions_on_sourceable ATTACH PARTITION public.blockchain_transactions_y2026_sourceable_type_sourceable_i_idx2;

    ALTER INDEX public.index_blockchain_transactions_on_sourceable ATTACH PARTITION public.blockchain_transactions_y2026_sourceable_type_sourceable_i_idx3;

    ALTER INDEX public.index_blockchain_transactions_on_sourceable ATTACH PARTITION public.blockchain_transactions_y2026_sourceable_type_sourceable_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_archive_batch_id ATTACH PARTITION public.blockchain_transactions_y2026m08_archive_batch_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_block_number ATTACH PARTITION public.blockchain_transactions_y2026m08_block_number_idx;

    ALTER INDEX public.index_blockchain_transactions_on_chainlink_request_id ATTACH PARTITION public.blockchain_transactions_y2026m08_chainlink_request_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_cluster_id ATTACH PARTITION public.blockchain_transactions_y2026m08_cluster_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_confirmed_at ATTACH PARTITION public.blockchain_transactions_y2026m08_confirmed_at_idx;

    ALTER INDEX public.blockchain_transactions_pkey ATTACH PARTITION public.blockchain_transactions_y2026m08_pkey;

    ALTER INDEX public.index_blockchain_transactions_in_flight ATTACH PARTITION public.blockchain_transactions_y2026m08_status_created_at_idx;

    ALTER INDEX public.index_blockchain_transactions_on_tx_hash ATTACH PARTITION public.blockchain_transactions_y2026m08_tx_hash_idx;

    ALTER INDEX public.index_blockchain_transactions_on_wallet_id ATTACH PARTITION public.blockchain_transactions_y2026m08_wallet_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_wallet_id_and_status ATTACH PARTITION public.blockchain_transactions_y2026m08_wallet_id_status_idx;

    ALTER INDEX public.index_blockchain_transactions_on_archive_batch_id ATTACH PARTITION public.blockchain_transactions_y2026m09_archive_batch_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_block_number ATTACH PARTITION public.blockchain_transactions_y2026m09_block_number_idx;

    ALTER INDEX public.index_blockchain_transactions_on_chainlink_request_id ATTACH PARTITION public.blockchain_transactions_y2026m09_chainlink_request_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_cluster_id ATTACH PARTITION public.blockchain_transactions_y2026m09_cluster_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_confirmed_at ATTACH PARTITION public.blockchain_transactions_y2026m09_confirmed_at_idx;

    ALTER INDEX public.blockchain_transactions_pkey ATTACH PARTITION public.blockchain_transactions_y2026m09_pkey;

    ALTER INDEX public.index_blockchain_transactions_in_flight ATTACH PARTITION public.blockchain_transactions_y2026m09_status_created_at_idx;

    ALTER INDEX public.index_blockchain_transactions_on_tx_hash ATTACH PARTITION public.blockchain_transactions_y2026m09_tx_hash_idx;

    ALTER INDEX public.index_blockchain_transactions_on_wallet_id ATTACH PARTITION public.blockchain_transactions_y2026m09_wallet_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_wallet_id_and_status ATTACH PARTITION public.blockchain_transactions_y2026m09_wallet_id_status_idx;

    ALTER INDEX public.index_blockchain_transactions_on_archive_batch_id ATTACH PARTITION public.blockchain_transactions_y2026m10_archive_batch_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_block_number ATTACH PARTITION public.blockchain_transactions_y2026m10_block_number_idx;

    ALTER INDEX public.index_blockchain_transactions_on_chainlink_request_id ATTACH PARTITION public.blockchain_transactions_y2026m10_chainlink_request_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_cluster_id ATTACH PARTITION public.blockchain_transactions_y2026m10_cluster_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_confirmed_at ATTACH PARTITION public.blockchain_transactions_y2026m10_confirmed_at_idx;

    ALTER INDEX public.blockchain_transactions_pkey ATTACH PARTITION public.blockchain_transactions_y2026m10_pkey;

    ALTER INDEX public.index_blockchain_transactions_in_flight ATTACH PARTITION public.blockchain_transactions_y2026m10_status_created_at_idx;

    ALTER INDEX public.index_blockchain_transactions_on_tx_hash ATTACH PARTITION public.blockchain_transactions_y2026m10_tx_hash_idx;

    ALTER INDEX public.index_blockchain_transactions_on_wallet_id ATTACH PARTITION public.blockchain_transactions_y2026m10_wallet_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_wallet_id_and_status ATTACH PARTITION public.blockchain_transactions_y2026m10_wallet_id_status_idx;

    ALTER INDEX public.index_blockchain_transactions_on_archive_batch_id ATTACH PARTITION public.blockchain_transactions_y2026m11_archive_batch_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_block_number ATTACH PARTITION public.blockchain_transactions_y2026m11_block_number_idx;

    ALTER INDEX public.index_blockchain_transactions_on_chainlink_request_id ATTACH PARTITION public.blockchain_transactions_y2026m11_chainlink_request_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_cluster_id ATTACH PARTITION public.blockchain_transactions_y2026m11_cluster_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_confirmed_at ATTACH PARTITION public.blockchain_transactions_y2026m11_confirmed_at_idx;

    ALTER INDEX public.blockchain_transactions_pkey ATTACH PARTITION public.blockchain_transactions_y2026m11_pkey;

    ALTER INDEX public.index_blockchain_transactions_in_flight ATTACH PARTITION public.blockchain_transactions_y2026m11_status_created_at_idx;

    ALTER INDEX public.index_blockchain_transactions_on_tx_hash ATTACH PARTITION public.blockchain_transactions_y2026m11_tx_hash_idx;

    ALTER INDEX public.index_blockchain_transactions_on_wallet_id ATTACH PARTITION public.blockchain_transactions_y2026m11_wallet_id_idx;

    ALTER INDEX public.index_blockchain_transactions_on_wallet_id_and_status ATTACH PARTITION public.blockchain_transactions_y2026m11_wallet_id_status_idx;

    ALTER INDEX public.index_telemetry_logs_on_chainlink_request_id ATTACH PARTITION public.telemetry_logs_default_chainlink_request_id_idx;

    ALTER INDEX public.idx_telemetry_logs_merkle_leaf_stamped ATTACH PARTITION public.telemetry_logs_default_merkle_leaf_created_at_idx;

    ALTER INDEX public.idx_telemetry_logs_oracle_dispatched ATTACH PARTITION public.telemetry_logs_default_oracle_status_idx;

    ALTER INDEX public.idx_telemetry_logs_oracle_fulfilled ATTACH PARTITION public.telemetry_logs_default_oracle_status_idx1;

    ALTER INDEX public.idx_telemetry_logs_oracle_failed ATTACH PARTITION public.telemetry_logs_default_oracle_status_idx2;

    ALTER INDEX public.index_telemetry_logs_on_chainlink_request_id ATTACH PARTITION public.telemetry_logs_y2026m08_chainlink_request_id_idx;

    ALTER INDEX public.idx_telemetry_logs_merkle_leaf_stamped ATTACH PARTITION public.telemetry_logs_y2026m08_merkle_leaf_created_at_idx;

    ALTER INDEX public.idx_telemetry_logs_oracle_dispatched ATTACH PARTITION public.telemetry_logs_y2026m08_oracle_status_idx;

    ALTER INDEX public.idx_telemetry_logs_oracle_failed ATTACH PARTITION public.telemetry_logs_y2026m08_oracle_status_idx1;

    ALTER INDEX public.idx_telemetry_logs_oracle_fulfilled ATTACH PARTITION public.telemetry_logs_y2026m08_oracle_status_idx2;

    ALTER INDEX public.index_telemetry_logs_on_chainlink_request_id ATTACH PARTITION public.telemetry_logs_y2026m09_chainlink_request_id_idx;

    ALTER INDEX public.idx_telemetry_logs_merkle_leaf_stamped ATTACH PARTITION public.telemetry_logs_y2026m09_merkle_leaf_created_at_idx;

    ALTER INDEX public.idx_telemetry_logs_oracle_dispatched ATTACH PARTITION public.telemetry_logs_y2026m09_oracle_status_idx;

    ALTER INDEX public.idx_telemetry_logs_oracle_failed ATTACH PARTITION public.telemetry_logs_y2026m09_oracle_status_idx1;

    ALTER INDEX public.idx_telemetry_logs_oracle_fulfilled ATTACH PARTITION public.telemetry_logs_y2026m09_oracle_status_idx2;

    ALTER INDEX public.index_telemetry_logs_on_chainlink_request_id ATTACH PARTITION public.telemetry_logs_y2026m10_chainlink_request_id_idx;

    ALTER INDEX public.idx_telemetry_logs_merkle_leaf_stamped ATTACH PARTITION public.telemetry_logs_y2026m10_merkle_leaf_created_at_idx;

    ALTER INDEX public.idx_telemetry_logs_oracle_dispatched ATTACH PARTITION public.telemetry_logs_y2026m10_oracle_status_idx;

    ALTER INDEX public.idx_telemetry_logs_oracle_failed ATTACH PARTITION public.telemetry_logs_y2026m10_oracle_status_idx1;

    ALTER INDEX public.idx_telemetry_logs_oracle_fulfilled ATTACH PARTITION public.telemetry_logs_y2026m10_oracle_status_idx2;

    ALTER INDEX public.index_telemetry_logs_on_chainlink_request_id ATTACH PARTITION public.telemetry_logs_y2026m11_chainlink_request_id_idx;

    ALTER INDEX public.idx_telemetry_logs_merkle_leaf_stamped ATTACH PARTITION public.telemetry_logs_y2026m11_merkle_leaf_created_at_idx;

    ALTER INDEX public.idx_telemetry_logs_oracle_dispatched ATTACH PARTITION public.telemetry_logs_y2026m11_oracle_status_idx;

    ALTER INDEX public.idx_telemetry_logs_oracle_failed ATTACH PARTITION public.telemetry_logs_y2026m11_oracle_status_idx1;

    ALTER INDEX public.idx_telemetry_logs_oracle_fulfilled ATTACH PARTITION public.telemetry_logs_y2026m11_oracle_status_idx2;

    ALTER TABLE public.blockchain_transactions
        ADD CONSTRAINT fk_blockchain_transactions_cluster_id FOREIGN KEY (cluster_id) REFERENCES public.clusters(id);

    ALTER TABLE public.blockchain_transactions
        ADD CONSTRAINT fk_blockchain_transactions_wallet_id FOREIGN KEY (wallet_id) REFERENCES public.wallets(id);

    ALTER TABLE ONLY public.wallets
        ADD CONSTRAINT fk_rails_1c72cbc225 FOREIGN KEY (tree_id) REFERENCES public.trees(id);

    ALTER TABLE ONLY public.wallets
        ADD CONSTRAINT fk_rails_28077d4aa2 FOREIGN KEY (organization_id) REFERENCES public.organizations(id);

    ALTER TABLE public.blockchain_transactions
        ADD CONSTRAINT fk_rails_ffe8ce2692 FOREIGN KEY (archive_batch_id) REFERENCES public.telemetry_archive_batches(id);
  SQL
end
