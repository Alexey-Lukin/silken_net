# SPDX-License-Identifier: AGPL-3.0-or-later
# firmware/test/Makefile — Host-based unit tests for SilkenNet firmware.
#
# Compiles extracted firmware logic with gcc on x86/x64.
# No ARM toolchain required — tests run on the build host.
#
# Usage:
#   make          — build & run all tests
#   make queen    — build & run queen tests only
#   make soldier  — build & run soldier tests only
#   make clean    — remove binaries

# [build_standard_variables] Honour env/CLI compiler+linker vars (`?=`/`+=`), never
# replace them: a packager/distro can pass e.g.
#   CFLAGS="-g -fstack-protector-strong -D_FORTIFY_SOURCE=2 -Wl,-z,relro" CC=clang
# and the project EXTENDS with its mandatory flags (-std=c11 -I.) on top. These are
# single-invocation gcc compile+link recipes, so CFLAGS-borne linker flags (-Wl,…)
# reach the linker too. Makes ASAN / distro-hardening easy to turn on (OpenSSF silver).
CC      ?= gcc
CFLAGS  += -Wall -Wextra -Wpedantic -std=c11 -I. -O2
BINDIR   = .

# [FW.2] OpenSSL flags via pkg-config (portable across macOS/Homebrew + Linux).
# Used by tests that link libcrypto for AES-CCM mock or HKDF: test_encryption,
# test_seed_derivation. Empty fallback if pkg-config absent.
OPENSSL_CFLAGS = $(shell pkg-config --cflags openssl 2>/dev/null)
OPENSSL_LIBS   = $(shell pkg-config --libs openssl 2>/dev/null || echo -lcrypto)

# Monocypher (pinned submodule) — Ed25519 для печатки батча Королеви (L1 QATT) і печатки
# OTA-контракту на Солдаті (FW.23). ⚠️ Визначено ТУТ, над правилами: make розгортає
# змінні в ПРЕРЕКВІЗИТАХ одразу під час читання правила, тож визначення нижче за
# `test_soldier` дало б там порожній шлях.
MONOCYPHER_SRC = ../extern/monocypher/src
MONOCYPHER_C   = $(MONOCYPHER_SRC)/monocypher.c $(MONOCYPHER_SRC)/optional/monocypher-ed25519.c
MONOCYPHER_INC = -I$(MONOCYPHER_SRC) -I$(MONOCYPHER_SRC)/optional

.PHONY: all queen soldier ota_seal bio_contract logmel audio_model encryption seed_derivation ccm downlink_ccm selftest sym_selftest rx_route at_engine uart_ring flash_kv flash_ring cifo_ring flash_ota logger_journal torn_bench logger_readout ktr_stand cold_frame dendro_cal tomst_rhythm frame_zero september_chart bench_selfcheck pot_dendro pull_mac attest key_ratchet cmd_queue bme280 ds18b20 tdma helium soft_timer helium_mac_smoke cad lora_phy tx_duty coverage size-check asan clean standby_wake rtc_source

all: queen soldier ota_seal bio_contract logmel audio_model encryption seed_derivation ccm downlink_ccm selftest sym_selftest rx_route at_engine uart_ring flash_kv flash_ring cifo_ring flash_ota logger_journal torn_bench logger_readout ktr_stand cold_frame dendro_cal tomst_rhythm frame_zero september_chart bench_selfcheck pot_dendro pull_mac attest key_ratchet cmd_queue bme280 ds18b20 tdma helium soft_timer helium_mac_smoke cad lora_phy tx_duty standby_wake rtc_source
# Склад списку судиться в обидва боки: кожне слово має правило, і кожне правило сюїти
# (`імʼя: $(BINDIR)/test_…`) стоїть у списку. Без цього друкарська помилка тиха: те саме слово
# стоїть у .PHONY, тож make бачить законну порожню ціль (мовчки, exit 0), і сюїта просто перестає
# бігти (2026-12-03: склеєні `pot_dendro ota_sha_guard` — дві сюїти поза гейтом, CI зелений).
# Стеля: греп за формою рядка правила; чи слово є в .PHONY, не судить.
	@for t in $^; do grep -q "^$$t:" Makefile || { echo "❌ ціль «$${t}» зі списку all не має правила в Makefile — сюїта не біжить"; exit 1; }; done
	@for t in $$(sed -n 's/^\([a-z0-9_]*\): $$(BINDIR)\/test_.*/\1/p' Makefile); do case " $^ " in *" $$t "*) ;; *) echo "❌ сюїта «$${t}» має правило в Makefile, але її немає у списку all — вона не біжить"; exit 1;; esac; done

# [HW.31 · HW.41 · FW.56 · FW.68] Друга половина — місця виклику в queen/main.c, яких host не компілює. need() —
# послідовності СУСІДНІХ рядків коду дослівно (коментарі в межах рядка й порожні рядки знято): init модема ·
# межі його команд · джерело байтів за межами розмови · відмова AES і незібраний PDU = провал · свіжий CSQ ·
# ворота з локальною тишею → мережа своєю розмовою, до DNS → батч за батчем лише за неї, доки кеш не порожній чи сервер не
# відмовив → лічильник провалу → poll, коли сервер узяв хоч один батч, і нова лічба провалів · [FW.2] батч — УВЕСЬ
# Queen_Send_Batch, сусідні послідовності діляться крайнім рядком: пакування справжнім Cifo_Pack_Batch → власні seq, IV,
# заголовок і підпис, пес перед ним → спроби, спільні на весь флаш → стрік чи звільнення рівно свого батча. Щілина тут
# дорога: умову «лише перший батч» довкола IV чи підпису не бачить ні host, ні сервер — він відповідає 2.04 ще до
# перевірки підпису, Королева звільняє слоти, і записи зникають ·
# мітка першого флашу · тригер із лічбою провалів · вікно пса · кадр із битим CRC до рингу не доходить (lora_phy_apply.h,
# судить test_lora_phy) · дренаж рингу: мить прийому з кадром, службові кадри й
# downlink сусідки — ДО рефлексу й кешу, рефлекс — лише за щойно почутим кадром із перших рук і в CCM-ері не за 16 Б ·
# маяк мовчить без часу, летить лише зашифрованим, а вуха після нього вертає він сам, а не кожен оберт із простроченим
# тактом (сам кадр — wall_time.h, судить test_soldier) · час — лише через Queen_Time_Now, а мітка — з конверта сервера, і
# порожній конверт спиняє дренаж черги (розбір — queen_time.h, судить тест) ·
# дедуп наказу перед луною й виконанням · зібране тіло OTA відкриває вікно ·
# блок печатки OTA лягає в трейлер, а вікно воскрешає лише той, що його довершив ·
# тишу до SOS і паузу між криками лічать хвилинами аптайму, і він же їде в пульсі конверта ·
# відмова HRNG: IV батча й nonce poll-у — з ключа (coap_iv.h, його судить test_encryption), а не з тіка ·
# блок AES стоїть у LoRa з ключем кластера — на старті й після CBC, в обох спробах (саму конфігурацію судить
# sym_selftest, що вертають її одразу — пін цілі ccm) ·
# на старті канарка — до вух модема, ключі — до CRYP, і тіло кожного завантажувача (сам читач слота — flash_keys.h, його судить тест).
# [FW.3 · FW.68] телеметрія лягає в кеш, а зойк 0x55 — лише в борг, і лише за допуском (cifo_cache.h · ota_rerequest_table.h, судить тест) ·
# [FW.60 · SEC.21] вхід ззовні: відповідь сервера виконують лише за своїм MID і тегом, звіреним до розшифрування (coap_pdu.h ·
# pull_mac.h, судить тест), команда вміщається в буфер, а збій CBC не виконує нічого; канарку сіє HRNG, а його відмова — нуль.
# Окремо: перед КОЖНОЮ розмовою з мережею годують пса, рефлекс кличуть рівно з двох місць, а кожен кадр в ефір списано на лімітер
# рядком вище, і питають його пʼять разів ([FW.61] tx_duty.h, судить test_tx_duty; без списання стеля 1 % була б лише в тесті).
# Викинув виклик, дав воротам мережеву тишу, поставив DNS перед мережею чи взяв ворота в «#if 0» або
# багаторядковий коментар — червоне. Змінив такий рядок свідомо — онови послідовність тим самим комітом.
# Стеля: текст, і вимкнений цілком блок разом із крайніми рядками послідовності він не бачить. Поведінку
# судять test_at_engine і test_queen на тих самих хедерах, а модем — стенд (RUNBOOK 5.2).
queen: $(BINDIR)/test_queen
	@./$(BINDIR)/test_queen
	@awk 'function need(s,   k, p, r) { r = all; k = 0; while ((p = index(r, "\n" s "\n")) > 0) { k++; r = substr(r, p + length(s) + 1) } \
	    if (k != 1) { print "FAIL [HW.31 · HW.41 · FW.1 · FW.3 · FW.20 · FW.56 · FW.68]: у queen/main.c " k " (очікувано 1) входжень рядків «" s "»"; bad = 1 } } \
	  BEGIN { all = "\n" } \
	  { c = $$0; gsub("/[*][^*]*[*]+([^/*][^*]*[*]+)*/", "", c); sub("//.*", "", c); gsub(/[ \t]+/, " ", c); gsub(/^ | $$/, "", c) } \
	  c == "" { next } \
	  { all = all c "\n" } \
	  c ~ /^UartAtIo [a-z_]+ = AT_LIMITS_NET\(HAL_GetTick\(\)\);$$/ { net++; if (prev != "HAL_IWDG_Refresh(&hiwdg);") { print "FAIL [FW.3]: queen/main.c:" NR " — розмова з мережею, а пса перед нею не погодовано"; bad = 1 } } \
	  c ~ /^UartAtIo [a-z_]+ = AT_LIMITS_LOCAL\(HAL_GetTick\(\), [13]u\);$$/ { loc++ } \
	  c ~ /^Queen_Reflex_Shots\(/ { shots++ } \
	  c ~ /Tx_Duty_Allows\(/ { asked++ } \
	  c ~ /Lora_Phy_Send\(/ && prev !~ /^Tx_Duty_Charge\(&g_tx_duty, HAL_GetTick\(\), [a-z_]+\);$$/ { print "FAIL [FW.61]: queen/main.c:" NR " — кадр не списано на лімітер ефіру рядком вище"; bad = 1 } \
	  { prev = c } \
	  END { if (shots != 2) { print "FAIL [FW.68]: викликів рефлексу " shots + 0 " — має бути 2 (30-Б телеметрія CCM-ери · 16-Б телеметрія ECB-ери)"; bad = 1 } \
	        if (asked != 5) { print "FAIL [FW.61]: питань до лімітера ефіру " asked + 0 " — має бути 5 (маяк · команда · борг · чанк чи печатка OTA · детур Helium)"; bad = 1 } \
	        need("void OnRxDone(uint8_t *payload, uint16_t size, int16_t rssi, int8_t snr)\n{\nif (Lora_Phy_Rx_Crc_Failed(&hsubghz.ErrorCode)) return;\nLoRa_Rx_Accept(payload, size, rssi, snr, HAL_GetTick());\n}"); \
	        need("while (LoRa_Rx_Ring_Pop(rx_payload, &rx_len, &rx_rssi, &rx_snr, &rx_ms))\n{\nHAL_IWDG_Refresh(&hiwdg);"); \
	        need("Queen_Reflex_Shots(ccm_did, 1u, rx_ms);\nProcess_And_Cache_Data(ccm_did, &rx_payload[4],\nrx_rssi, rx_snr, EDGE_FMT_CCM_AIR);"); \
	        need("if (decrypted_payload[0] == OTA_REQ_MARKER) {\nuint16_t body_total = (uint16_t)((pending_ota_size + 10u) / 11u);\nuint8_t body_held = Ota_Body_Complete(pending_ota_size, ota_chunk_bitmap,\nota_chunks_received);\nuint16_t seal_total_held = (seal_segments_received == OTA_SEAL_ALL_RECEIVED)\n? (uint16_t)(((uint16_t)pending_ota_seal_chunks[0][3] << 8) | pending_ota_seal_chunks[0][4])\n: 0u;\nif (Ota_Rr_Admissible((const uint8_t*)decrypted_payload, body_total, body_held,\nseal_total_held)) {\n(void)Ota_Rr_Record(&g_ota_rr, (const uint8_t*)decrypted_payload);\n}\nLora_Phy_Listen(LORA_RX_INFINITE);\ncontinue;\n}"); \
	        need("if (decrypted_payload[0] == SYNC_REQ_MARKER &&\ndecrypted_payload[10] == SYNC_REQ_MAGIC_BYTE) {\nif (Queen_Reflex_In_Time(rx_ms, HAL_GetTick())) {\nlast_beacon_time = HAL_GetTick() - TIME_BEACON_INTERVAL_MS - 1u;\n}\nLora_Phy_Listen(LORA_RX_INFINITE);\ncontinue;\n}\nif (Device_Event_Is(decrypted_payload)) {"); \
	        need("queen_evt_count++;\nLora_Phy_Listen(LORA_RX_INFINITE);\ncontinue;\n}\nif (Queen_Rx_Is_Downlink(decrypted_payload)) {\nLora_Phy_Listen(LORA_RX_INFINITE);\ncontinue;\n}\nuint32_t sender_id = ((uint32_t)decrypted_payload[0] << 24) |"); \
	        need("#if FW2_CCM_ENABLED\n(void)sender_id;\nif (Queen_Rx_First_Hand(decrypted_payload) && ccm_legacy_telemetry_drops < 0xFFFFu) {\nccm_legacy_telemetry_drops++;\n}\n#else\nQueen_Reflex_Shots(sender_id, Queen_Rx_First_Hand(decrypted_payload), rx_ms);\nProcess_And_Cache_Data(sender_id, decrypted_payload, current_rssi, current_snr,\nEDGE_FMT_ECB16);\n#endif"); \
	        need("void Process_And_Cache_Data(uint32_t uid, const uint8_t* payload, int8_t rssi, int8_t snr,\nuint8_t fmt)\n{\n(void)Cifo_Upsert(forest_cache, &cache_count, uid, payload, rssi, snr, fmt, CIFO_SPILL_HOOK);\n}"); \
	        need("static void Apply_Server_Time(uint32_t server_unix_ts)\n{\nqueen_unix_ts = server_unix_ts;\nqueen_unix_ts_local_tick = HAL_GetTick();\n}\nstatic uint32_t Get_Current_Unix_Ts(void)\n{\nreturn Queen_Time_Now(&queen_unix_ts, queen_unix_ts_local_tick, HAL_GetTick());\n}"); \
	        need("if (!Coap_Reply_Extract_Payload(poll_reply, reply_len, coap_mid,\n&envelope, &env_len)) return;\nif (env_len == 0u) return;\nif (!Pull_Mac_Reply_Verify(coap_key, qm, envelope, &env_len)) {\nQueen_Count_Reply_Tag_Reject();\nreturn;\n}\nif (!Handle_CoAP_Command((uint8_t *)(uintptr_t)envelope, env_len)) break;"); \
	        need("if (env_len == 0u) return;\nif (!Pull_Mac_Reply_Verify(coap_key, qm, envelope, &env_len)) {\nQueen_Count_Reply_Tag_Reject();\nreturn;\n}\n(void)Handle_CoAP_Command((uint8_t *)(uintptr_t)envelope, env_len);\ng_ota_fetch_next_ch++;"); \
	        need("int Handle_CoAP_Command(uint8_t* payload, uint16_t len)\n{\nif (len < 32 || len > (CMD_DECRYPT_BUF_SIZE + 16)) return 0;\nuint16_t ciphertext_len = len - 16;\nuint16_t aligned = ((ciphertext_len + 15) / 16) * 16;\nif (aligned > CMD_DECRYPT_BUF_SIZE) return 0;\nHAL_StatusTypeDef cbc_status = Silken_Cbc256_Run(&hcryp, coap_key, 0, payload,\n(uint32_t*)(payload + 16),\n(uint32_t*)cmd_decrypt_buf, aligned / 4);\nRestore_ECB_Mode();\nif (cbc_status != HAL_OK) return 0;\ncmd_decrypt_buf[CMD_DECRYPT_BUF_SIZE - 1] = \047\\0\047;\nuint8_t* inner_payload = cmd_decrypt_buf;"); \
	        need("uint8_t* inner_payload = cmd_decrypt_buf;\nuint16_t inner_aligned = aligned;\nuint32_t server_unix_ts = 0u;\nconst uint16_t envelope_len = Queen_Time_Envelope(cmd_decrypt_buf, aligned, &server_unix_ts);\nif (envelope_len != 0u) {\nApply_Server_Time(server_unix_ts);\ninner_payload = cmd_decrypt_buf + envelope_len;\ninner_aligned = (uint16_t)(aligned - envelope_len);\nif (inner_aligned == 0 || inner_payload[0] == 0x00u) return 0;\n}"); \
	        need("if ((HAL_GetTick() - last_beacon_time) > TIME_BEACON_INTERVAL_MS) {\nif (Broadcast_Time_Beacon()) {\nlast_beacon_time = HAL_GetTick();\n}\n}\n}\n}"); \
	        need("uint32_t now = Get_Current_Unix_Ts();\nif (now == 0) return 1u;\nconst uint32_t air = Lora_Phy_Time_On_Air_Ms(LORA_PHY_PREAMBLE_SYMBOLS, 16u);\nif (!Tx_Duty_Allows(&g_tx_duty, HAL_GetTick(), air, TX_DUTY_BEACON)) return 0u;\nuint8_t plaintext[SILKEN_BEACON_PLAINTEXT_SIZE];\nuint8_t ciphertext[16] = {0};\nSilken_Beacon_Build(plaintext, now);\n#if ARCH26_TDMA_ENABLED\nTdma_Pack_Beacon_Bytes(TDMA_PERIOD_MIN, TDMA_WINDOW_100MS,\nTDMA_SLOT_COUNT, TDMA_PHASE_4S, &plaintext[5]);\n#endif\nHAL_CRYP_Encrypt(&hcryp, (uint32_t*)plaintext, 4, (uint32_t*)ciphertext, 1000);\nTx_Duty_Charge(&g_tx_duty, HAL_GetTick(), air);\nHAL_Delay(Lora_Phy_Send(ciphertext, 16, LORA_PHY_PREAMBLE_SYMBOLS));\nLora_Phy_Listen(LORA_RX_INFINITE);\nreturn 1u;"); \
	        need("static void Queen_Reflex_Shots(uint32_t heard_did, uint8_t first_hand, uint32_t heard_ms)\n{\nif (!first_hand || !Queen_Reflex_In_Time(heard_ms, HAL_GetTick())) return;"); \
	        if (net != 5 || loc != 2) { print "FAIL [FW.56]: розмов із мережевими межами " net + 0 ", із локальними " loc + 0 " — має бути 5 (мережа · батч · подія · poll · OTA) і 2 (CSQ · ворота)"; bad = 1 } \
	        need("const uint32_t quiet_since = HAL_GetTick();\nwhile (At_Keep_Waiting((const UartAtIo *)io, HAL_GetTick(), quiet_since)) {\n(void)Uart_Ring_Sync();\nif (Uart_Ring_Pop(&uart_rx_ring, b)) return 1;\n}\nreturn 0;"); \
	        need("Sim7070_Init_Run(Queen_Init_Transact, NULL);\nTx_Duty_Init(&g_tx_duty, HAL_GetTick());"); \
	        need("UartAtIo io = { HAL_GetTick() + budget_ms, budget_ms };\nAt_Engine_Reset(&at_engine_state);\nUart_Rx_Drain_Stale();\nif (HAL_UART_Transmit(&huart1, (uint8_t*)command, strlen(command), 1000) != HAL_OK) return;"); \
	        need("UartAtIo csq_io = AT_LIMITS_LOCAL(HAL_GetTick(), 1u);\nSim7070Io csq_m = { Uart_At_Source, Uart_At_Sink, &csq_io };\nUart_Rx_Drain_Stale();\n(void)Sim7070_Read_Csq(&csq_m, &at_engine_state, &g_last_csq);"); \
	        need("hiwdg.Init.Prescaler = IWDG_PRESCALER_256;\nhiwdg.Init.Window = IWDG_WINDOW_DISABLE;\nhiwdg.Init.Reload = QUEEN_IWDG_RELOAD;"); \
	        need("Uart_Rx_Drain_Stale();\nUartAtIo lte_io = AT_LIMITS_LOCAL(HAL_GetTick(), 3u);\nSim7070Io lte_m = { Uart_At_Source, Uart_At_Sink, &lte_io };\nuint8_t net_ok = (uint8_t)Sim7070_Ensure_Lte_Only(&lte_m, &at_engine_state);\nif (net_ok) {\nHAL_IWDG_Refresh(&hiwdg);\nUartAtIo net_io = AT_LIMITS_NET(HAL_GetTick());\nSim7070Io net_m = { Uart_At_Source, Uart_At_Sink, &net_io };\nnet_ok = (uint8_t)(Sim7070_Ensure_Pdp(&net_m, &at_engine_state) &&\n(coap_server_ip[0] != \047\\0\047 ||\nSim7070_Resolve_Host(&net_m, &at_engine_state, COAP_SERVER_HOST,\ncoap_server_ip, sizeof coap_server_ip)));\n}\nuint8_t delivered = 0;\nuint8_t send_success;\nuint8_t attempts = 0;\ndo {\nsend_success = (uint8_t)(net_ok && attempts < COAP_MAX_RETRIES && Queen_Send_Batch(&attempts));\nif (send_success) delivered++;\n} while (send_success && cache_count > 0u);\nif (!send_success) g_coap_fail_count++;"); \
	        need("static uint8_t Queen_Send_Batch(uint8_t *attempts)\n{\nuint8_t packed_count = 0;\nconst uint16_t offset = Cifo_Pack_Batch(forest_cache, &cache_count,\nFW2_CCM_ENABLED ? EDGE_FMT_CCM_AIR : EDGE_FMT_ECB16,\nbinary_batch_buffer, &packed_count);\nuint16_t padded_size = ((offset + 15) / 16) * 16;\nmemset(binary_batch_buffer + offset, 0, padded_size - offset);\nuint32_t batch_iv[4];\ncoap_flush_seq++;"); \
	        need("coap_flush_seq++;\nhrng.Instance = RNG;\nHAL_RNG_Init(&hrng);\nuint8_t hrng_ok = 1U;\nfor (uint8_t i = 0U; i < 4U; i++) {\nif (HAL_RNG_GenerateRandomNumber(&hrng, &batch_iv[i]) != HAL_OK) {\nhrng_ok = 0U;\nbreak;\n}\n}\nif (!hrng_ok) {\ncoap_fallback_iv((uint8_t *)batch_iv,\n(const uint8_t *)coap_key, sizeof(coap_key),\nHAL_GetTick(), djb2_hash(queen_uid, strlen(queen_uid)),\nqueen_unix_ts, coap_flush_seq);\n}\nHAL_RNG_DeInit(&hrng);\nstatic uint8_t batch_attest_buffer[QATT_BUFFER_SIZE] __attribute__((aligned(4)));\nmemcpy(batch_attest_buffer + QATT_IV_OFFSET, batch_iv, QATT_IV_LEN);\nHAL_StatusTypeDef cbc_status = HAL_OK;\nif (padded_size > 0) {\ncbc_status = Silken_Cbc256_Run(&hcryp, coap_key, 1, batch_attest_buffer + QATT_IV_OFFSET,\n(uint32_t*)binary_batch_buffer,\n(uint32_t*)(batch_attest_buffer + QATT_CT_OFFSET), padded_size / 4);\n}\nRestore_ECB_Mode();"); \
	        need("Restore_ECB_Mode();\nif (cbc_status != HAL_OK) return 0u;\nconst uint8_t *coap_payload = batch_attest_buffer + QATT_IV_OFFSET;\nuint16_t total_size = (uint16_t)(QATT_IV_LEN + padded_size);\nif (ed25519_ready) {\nuint8_t health_flags = 0u;\n#if FW2_CCM_ENABLED\nhealth_flags |= QATT_HFLAG_CCM_ERA;\nif (ccm_legacy_telemetry_drops > 0u) health_flags |= QATT_HFLAG_LEGACY_DROPS;\nif (ccm_spoof_drops > 0u) health_flags |= QATT_HFLAG_CCM_SPOOF;\n#endif\n#if ARCH35_RING_ENABLED\nif (queen_ring.ring.mounted) health_flags |= QATT_HFLAG_RING;\n#endif\nhealth_flags |= Qatt_Health_Reset_Bits(g_reset_cause);"); \
	        need("health_flags |= Qatt_Health_Reset_Bits(g_reset_cause);\nQatt_Write_Header(batch_attest_buffer + QATT_HDR_OFFSET,\nGet_Current_Unix_Ts(), coap_flush_seq,\nQueen_Uptime_Minutes(&g_uptime, HAL_GetTick()),\ncache_count,\n(lora_rx_drops > 255u) ? 255u : (uint8_t)lora_rx_drops,\ng_coap_fail_count,\ng_last_csq,\nhealth_flags);\nuint16_t prefix_len = Qatt_Compose_Prefix(batch_attest_buffer,\nQATT_HDR_OFFSET, queen_uid);\nif (prefix_len != 0u) {\nHAL_IWDG_Refresh(&hiwdg);\nconst uint8_t *msg = batch_attest_buffer + QATT_HDR_OFFSET - prefix_len;\nsize_t msg_len = (size_t)prefix_len + QATT_HEADER_LEN\n+ QATT_IV_LEN + padded_size;\ncrypto_ed25519_sign(batch_attest_buffer + QATT_CT_OFFSET + padded_size,\ned25519_secret, msg, msg_len);\ncoap_payload = batch_attest_buffer + QATT_HDR_OFFSET;\ntotal_size = (uint16_t)(QATT_HEADER_LEN + QATT_IV_LEN\n+ padded_size + QATT_SIG_LEN);\n}\n}\nstatic uint8_t coap_pdu_buf[sizeof(batch_attest_buffer) + 64];"); \
	        need("static uint8_t coap_pdu_buf[sizeof(batch_attest_buffer) + 64];\ncoap_mid++;\nuint16_t pdu_len = Coap_Build_Put(coap_pdu_buf, sizeof coap_pdu_buf, coap_mid,\n\"telemetry\", \"batch\", queen_uid,\ncoap_payload, total_size);\nif (pdu_len == 0u) return 0u;\nuint8_t send_success = 0;\nfor (; *attempts < COAP_MAX_RETRIES && !send_success; (*attempts)++) {\nHAL_IWDG_Refresh(&hiwdg);\nUartAtIo io = AT_LIMITS_NET(HAL_GetTick());\nSim7070Io m = { Uart_At_Source, Uart_At_Sink, &io };\nsend_success = (uint8_t)Sim7070_Coap_Put(&m, &at_engine_state,\ncoap_server_ip, COAP_SERVER_PORT,\ncoap_pdu_buf, pdu_len, coap_mid);\nif (!send_success && *attempts + 1u < COAP_MAX_RETRIES) {\n(void)Sim7070_Ensure_Pdp(&m, &at_engine_state);\n}\n}\nif (!send_success) {\nif (Coap_Reresolve_Due(++coap_consec_fail)) {\ncoap_server_ip[0] = \047\\0\047;\ncoap_consec_fail = 0;\n}\nreturn 0u;\n}\ncoap_consec_fail = 0;\ng_uplink_ok_min = Queen_Uptime_Minutes(&g_uptime, HAL_GetTick());\nconst uint8_t from_ring = Cifo_Release_Batch(forest_cache, &cache_count, packed_count);\n#if ARCH35_RING_ENABLED\nCifo_Ring_Delivered(&queen_ring, from_ring);\n#else\n(void)from_ring;\n#endif\nreturn 1u;\n}"); \
	        need("uint32_t last_flush_time = HAL_GetTick() - FLUSH_INTERVAL_MS;\nuint8_t flush_fails = 0;"); \
	        need("if (Flush_Due(cache_count, flush_fails, HAL_GetTick() - last_flush_time, FLUSH_INTERVAL_MS + current_jitter)) {\nif (cache_count > 0 || ed25519_ready) {\nflush_fails = Flush_Cache_To_Rails(flush_fails);\nlast_flush_time = HAL_GetTick();"); \
	        need("#if ARCH35_RING_ENABLED\nif (!queen_ring.ring.mounted) Queen_Ring_Mount();\nif (send_success) Cifo_Ring_Refill(&queen_ring, forest_cache, &cache_count);\nelse Cifo_Ring_Park(&queen_ring, forest_cache, &cache_count);\n#endif\nif (delivered > 0u) Queen_Poll_Downlink();"); \
	        need("static void Cifo_Spill_To_Ring(EdgeCache *victim)\n{\nCifo_Ring_Spill(&queen_ring, victim);\n}\n#define CIFO_SPILL_HOOK Cifo_Spill_To_Ring\n#else"); \
	        need("static int W25_Answers(void)\n{\nuint8_t id = 0;\nint ok = W25_Xfer_Begin(W25_CMD_JEDEC, 0, 0) &&\nHAL_SPI_Receive(&hspi1, &id, 1, W25_SPI_TO_MS) == HAL_OK;\nW25Q32_CS_HIGH();\nreturn ok && id == W25_MANUFACTURER;\n}"); \
	        need("static int Ring_Ops_Read(void *io, uint32_t addr, uint8_t *buf, uint32_t len)\n{\n(void)io;\nif (!W25_Answers()) return 0;"); \
	        need("static void Queen_Ring_Mount(void)\n{\n(void)FlashRing_Mount(&queen_ring.ring, &queen_ring_ops, NULL, FLASH_RING_W25Q32_SECTORS);\n}"); \
	        need("#if ARCH35_RING_ENABLED\nQueen_Ring_Mount();\n#endif"); \
	        need("#endif\nif (delivered > 0u) Queen_Poll_Downlink();\nreturn Flush_Fails_Next(fails, delivered, send_success);\n}"); \
	        need("uint8_t was_duplicate = Cmd_Dedup_Check(djb2_hash(p, tok_len));\nCmd_Copy_Token(g_last_acked_cmd_token, p, tok_len);\nif (was_duplicate == 1) {\nreturn 1;\n}"); \
	        need("} else if (inner_aligned > 0 && inner_payload[0] == OTA_MARKER) {\nif (Ota_Body_Accept(inner_payload, inner_aligned) == OTA_CHUNK_COMPLETED) {\ncurrent_ota_chunk_idx = 0;\nota_is_active = 1;\n}\n}"); \
	        need("else if (inner_aligned >= 16 && inner_payload[0] == OTA_SEAL_MARKER) {\nif (Ota_Seal_Accept(inner_payload) &&\nOta_Late_Trailer_Resurrects(seal_segments_received,\nOTA_SEAL_ALL_RECEIVED,\nota_is_active, pending_ota_size,\nota_chunk_bitmap, ota_chunks_received)) {\nseal_broadcast_phase = 1;\ncurrent_seal_seg_idx = 0;\nota_is_active = 1;\n}\n}"); \
	        need("const uint32_t uptime_min = Queen_Uptime_Minutes(&g_uptime, HAL_GetTick());\nuint8_t fill_pct = (uint8_t)(((uint32_t)cache_count * 100u) / CACHE_MAX_ENTRIES);\nif (Helium_Sos_Should_Fire(uptime_min - g_uplink_ok_min, uptime_min - g_helium_sos_min,\nfill_pct, 1)) {"); \
	        need("if (queen_helium_lorawan_uplink(sos)) {\ng_helium_sos_min = uptime_min;\n}"); \
	        need("static void Restore_ECB_Mode(void)\n{\nif (Silken_Ecb128_Init(&hcryp, aes_key) != HAL_OK) {\n__HAL_RCC_AES_FORCE_RESET();\n__HAL_RCC_AES_RELEASE_RESET();\nif (Silken_Ecb128_Init(&hcryp, aes_key) != HAL_OK) {\nNVIC_SystemReset();\n}\n}\n}"); \
	        need("if (!ok) {\ncoap_poll_nonce_seq++;\ncoap_fallback_iv((uint8_t *)w, (const uint8_t *)coap_key, sizeof(coap_key),\nHAL_GetTick(), djb2_hash(queen_uid, strlen(queen_uid)),\nqueen_unix_ts, 0x80000000u | coap_poll_nonce_seq);\n}"); \
	        need("static void MX_CRYP_Init(void)\n{\nhcryp.Instance = AES;\n(void)Silken_Ecb128_Init(&hcryp, aes_key);\n}"); \
	        need("SystemClock_Config();\n{\nuint32_t canary_r = 0;\nhrng.Instance = RNG;\nif (HAL_RNG_Init(&hrng) == HAL_OK) {\nif (HAL_RNG_GenerateRandomNumber(&hrng, &canary_r) != HAL_OK) canary_r = 0;\nuint32_t mid_r = 0;\nif (HAL_RNG_GenerateRandomNumber(&hrng, &mid_r) == HAL_OK) coap_mid = (uint16_t)mid_r;\nHAL_RNG_DeInit(&hrng);\n}\n__stack_chk_guard = Canary_Guard_Derive(\ncanary_r, HAL_GetTick() ^ (uint32_t)(uintptr_t)&canary_r);\n}"); \
	        need("MX_SUBGHZ_Init();\nMX_USART1_RX_DMA_Init();\nLoad_AES_Key();\nLoad_CoAP_Key();\nLoad_Ed25519_Seed();\nMX_CRYP_Init();\nMX_IWDG_Init();"); \
	        need("static void Load_AES_Key(void)\n{\nif (!Flash_Key_Read((const uint32_t *)FLASH_KEY_ADDR, FLASH_KEY_MAGIC, aes_key, FLASH_KEY_WORDS)) Error_Handler();\n}"); \
	        need("static void Load_CoAP_Key(void)\n{\n(void)Flash_Key_Read((const uint32_t *)FLASH_COAP_KEY_ADDR, FLASH_COAP_KEY_MAGIC, coap_key, FLASH_COAP_KEY_WORDS);\n}"); \
	        need("static void Load_Ed25519_Seed(void)\n{\nuint8_t seed[32];\nif (!Flash_Key_Read_Bytes((const uint32_t *)FLASH_ED25519_SEED_ADDR, FLASH_ED25519_SEED_MAGIC,\nseed, FLASH_ED25519_SEED_WORDS)) return;\ncrypto_ed25519_key_pair(ed25519_secret, ed25519_pub, seed);\ned25519_ready = 1;\n}"); \
	        exit bad }' ../queen/main.c

# [SEC.42] Друга половина — носій ДИСЦИПЛІНИ календаря, якої host-тест не бачить (main.c хост
# не компілює): один виклик застосування маяка з тим самим станом, дослівний шов і його читач,
# жодного іншого писача календаря, бази delta_t чи DR1. Що саме й де його стеля — шапка скрипта.
soldier: $(BINDIR)/test_soldier
	@./$(BINDIR)/test_soldier
	@python3 ../../tools/firmware/check_sec42_calendar.py
# [SEC.20] Вікно контракту в main.c (contract_guard.h), якого host не компілює. Дві половини: (1) кожен
# вхід у байткод — між Soldier_Contract_Window(1u) і (0u), пряма лінія без виходу посередині; (2) Q —
# послідовності СУСІДНІХ рядків коду дослівно, від рядка-якоря до якоря: відновлення DR0 до запису вікна ·
# старт контракту: біжить лише придатна сторінка (flash_ota.h, судить тест), вирок зі стиранням, приплив і звіт · байт контракту
# CCM — за перевіркою · запис біта · межа · застосування OTA · рятівник PVD · [FW.17] відкинута адресна команда стану не
# міняє · [SEC.21] сів канарки, її слід і постріл 0x57 одразу за джитером із негайним записом залишку · [FW.21 · FW.6 · ARCH.21] пам'ять між пробудженнями: EMA й стан
# Лоренца — ті самі регістри перед сном, у брауноуті й на старті, сміття стану не стає (карта — 03_01 §2, слова EMA — ema_filter.h,
# судить тест) · [ARCH.41-B] акустичний байт — через свою функцію · [FW.1 · FW.2 (в)] ключі на старті: порядок (KEYB — після
# KEYL, бо відступає на нього; MX_CRYP_Init — після всіх і на KEYB) і тіла завантажувачів, тобто котрий слот і що робить порожній
# (сам читач — flash_keys.h, його судить тест) · [FW.30] доба холодного старту — з календаря, синку і його віку, стан —
# float32, як RTC, а кличуть його лише без стану й з K_seed ·
# [FW.5 · FW.21 · FW.50] вхід балів: Δt із календаря, VDDA й температура — зі своїх каналів АЦП, EMA — повз сентинел, а вибір
# «EMA чи не виміряно» — одне число і для контракту, і для дроту (wall_time.h · ema_filter.h · adc_convert.h, судить тест) ·
# [FW.10] морозна відмова веде в сон · [FW.2 · SEC.41] CCM-кадр: котре живе значення в котрому аргументі plaintext, статус контракту
# в ньому й передача лише зібраного; лічильник кадрів — це nonce: DID і журнал на старті, межа й зерно, новий лічильник у nonce,
# збереження лише після шифру, межа й ущільнення в КЕНОЗИСІ (fc_hiwater.h · lora_ccm.h, судять цілі flash_kv і ccm) ·
# [FW.20-S2 · ARCH.41-C] hello замість телеметрії, зойк 0x56 поверх неї і лічильники пробуджень, з яких
# вони живуть (рішення й кадр — wall_time.h, судить тест) · [FW.23 · FW.27-B] кадр OTA веде у збирання (ota_assembly.h, судить тест),
# а APPLY — запис, приплив, скид саме в цьому порядку; зойк — між кінцем прийому й сном · [FW.2] прийом: колбек радіо
# кладе лише кадр із цілим CRC (lora_phy_apply.h, судить test_lora_phy), що вміщається в буфер, прапорець — останнім, а кадр не на 16 Б до розшифрування не доходить ·
# [FW.20-S2] ретрансляція маяка за гейтом: журнал мітять після передачі (рішення — beacon_dedup.h, судить тест) · [FW.2 I-HW]
# сторожа межі FC одразу перед пакуванням обох CCM-кадрів, телеметрії й паніки (третій кадр приходить сюди разом зі своєю).
# Тож «#if 0», «if (0)» чи перестановка всередині червоніють; вимкнений цілком блок разом із якорями — ні. Змінив такий
# рядок свідомо — онови послідовність тим самим комітом.
# [SEC.21] Чого послідовності не бачать, тримають два переліки. tx — УСІ кадри файла за порядком, із мітками перед 0x57
# і перед вухом: кадр услід за hello чи телеметрією гине під відповіддю Королеви (half-duplex), тож новий чи переставлений
# червонить. np — рядки, що міняють залишок пострілів: перезарядка будь-де повернула б слід, який не гасне. Стеля tx:
# виклику функції, яка сама передає (така одна — паніка, без викликача), він не бачить.
# Стеля: текст. Що біт переживає скид, каже RM0461 §2.3 (SRAM «Retained» за SRAM_RST = 1); сам біт — стенд (RUNBOOK 2.5).
	@awk 'function need(n, s,   k, p, r) { r = all; k = 0; while ((p = index(r, "\n" s "\n")) > 0) { k++; r = substr(r, p + length(s) + 1) } \
	    if (k != n) { print "FAIL [SEC.20 · SEC.21 · FW.1 · FW.2 · FW.5 · FW.6 · FW.10 · FW.20 · FW.21 · FW.23 · FW.50]: у main.c " k " (очікувано " n ") входжень рядків «" s "»"; bad = 1 } } \
	  BEGIN { all = "\n" } \
	  { c = $$0; gsub("/[*][^*]*[*]+([^/*][^*]*[*]+)*/", "", c); sub("//.*", "", c); gsub(/[ \t]+/, " ", c); gsub(/^ | $$/, "", c) } \
	  c == "" { next } \
	  { all = all c "\n" } \
	  c ~ /Soldier_Build_CCM_LoRa_Packet\(/ { nccm++ } \
	  c == "if (canary_evt_shots > 0u) {" { tx = tx " | 0x57:" } \
	  c == "if (vcap_voltage > VCAP_LISTEN_THRESHOLD) {" { tx = tx " | вухо:" } \
	  match(c, /Lora_Phy_Send\([^,]*/) { tx = tx " " substr(c, RSTART + 14, RLENGTH - 14) } \
	  c ~ /canary_evt_shots *(=[^=]|[-+|&^]=|\+\+|--)|(\+\+|--|&)canary_evt_shots/ { np++ } \
	  c == "Soldier_Contract_Window(1u);" { if (w) { print "FAIL [SEC.20]: вікно контракту відкрито двічі, рядок " NR; bad = 1 } w = 1; no++; next } \
	  c == "Soldier_Contract_Window(0u);" { if (w) nc++; else nf++; w = 0; next } \
	  c ~ /(mrb_load_irep|mrb_funcall_argv|mrb_funcall|mrb_full_gc)\(/ { nv++; if (!w) { print "FAIL [SEC.20]: байткод контракту поза вікном DR0[14] — його зависання старт не полічить, рядок " NR ": " c; bad = 1 } } \
	  w && c ~ /(^|[^A-Za-z0-9_])(goto|return|break|continue)([^A-Za-z0-9_]|$$)/ { print "FAIL [SEC.20]: вихід із вікна контракту повз закриття, рядок " NR ": " c; bad = 1 } \
	  c ~ /ota_vm_error_streak *(\+\+|\+=)|\+\+ota_vm_error_streak|contract_window_open *(\+|\|)?= / { if (c !~ /^uint8_t / ) nw++ } \
	  END { if (no != 2 || nc != 2 || nf != 2) { print "FAIL [SEC.20]: відкриттів · закриттів · закриттів поза колом — " no + 0 " · " nc + 0 " · " nf + 0 ", має бути 2 · 2 · 2 (межа й старт)"; bad = 1 } \
	        if (nv != 4) { print "FAIL [SEC.20]: входів у байткод " nv + 0 ", очікувано 4 (load · ccm_state · calculate_state · full_gc) — новий мусить стати у вікно"; bad = 1 } \
	        if (nw != 2) { print "FAIL [SEC.20]: писачів біта вікна чи рухів лічильника повз contract_guard.h — " nw + 0 ", має бути 2 (вікно й рятівник PVD)"; bad = 1 } \
	        need(1, "static void Soldier_Contract_Window(uint8_t open)\n{\ncontract_window_open = open;\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word());\n}"); \
	        need(1, "{\nuint32_t canary_r = 0;\nif (HAL_RNG_GenerateRandomNumber(&hrng, &canary_r) != HAL_OK) canary_r = 0;\n__stack_chk_guard = Canary_Guard_Derive(\ncanary_r, HAL_GetTick() ^ (uint32_t)(uintptr_t)&canary_r);\n}"); \
	        need(1, "mrb_value pt_str = mrb_str_new(mrb, (const char *)ccm_pt, FW2_CCM_PLAINTEXT_LEN);\nmrb_value ruby_result = mrb_funcall_argv(mrb, mrb_top_self(mrb),\nmrb_intern_lit(mrb, \"ccm_state\"), 1, &pt_str);\nif (!mrb->exc && mrb_integer_p(ruby_result) &&\nCcm_Contract_Status_Ok((long long)mrb_integer(ruby_result))) {\nlora_payload[10] = (uint8_t)mrb_integer(ruby_result);\nota_vm_error_streak = 0;\n} else {\nSoldier_Contract_Failed(mrb);\n}"); \
	        need(1, "static void Soldier_Dl_Cmd_Receive(const uint8_t *frame, uint16_t len)\n{\nif (len == 0u || !Soldier_Dl_Opcode_Live(frame[0])) return;\nuint32_t dlfc = 0;\nDlCcmResult r = Dl_Ccm_Open(&hcryp, aes_key, frame, len, tree_did,\ndl_last_dlfc, dl_cmd_body, &dlfc);\nMX_CRYP_Init();\nif (r != DL_CCM_OK) return;\ndl_cmd_op = frame[0];\ndl_cmd_dlfc = dlfc;\ndl_cmd_pending = 1;\n}"); \
	        need(1, "{\nconst SoldierDr0 dr0 = Soldier_Dr0_Unpack(HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR0));\nacoustic_events = dr0.acoustic_events;\npanic_frame_counter = dr0.panic_counter;\nota_vm_error_streak = dr0.vm_err_streak;\ncanary_evt_shots = dr0.canary_shots;\nsoldier_reset_cause = Silken_Reset_Cause_Resolve(boot_from_standby, boot_rcc_csr,\nboot_fault_marker, dr0.reset_cause);\nContract_Boot_Count(dr0.contract_open, boot_from_standby, soldier_reset_cause, &ota_vm_error_streak);\nif (panic_frame_counter == 0) {\nuint32_t r = 0;\nif (HAL_RNG_GenerateRandomNumber(&hrng, &r) == HAL_OK) {\npanic_frame_counter = (uint16_t)((r & PANIC_COUNTER_MASK) | 0x0001u);\n} else {\npanic_frame_counter = (uint16_t)((HAL_GetTick() & PANIC_COUNTER_MASK) | 0x0001u);\n}\n}\n}\nSoldier_Contract_Window(0u);\nlast_wakeup_timestamp = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR1);"); \
	        need(1, "uint32_t live_contract_version = 0u;\nint contract_live =\nFlash_Contract_Boot_Usable(&g_ota_flash_ops, (void *)0, FLASH_PAGE_SIZE, &silken_flash_eccd_hits,\n&live_contract_version);\nif (Contract_Fail_Verdict((uint8_t)contract_live, &ota_vm_error_streak)) {\n(void)Ota_Hal_Erase((void *)0, OTA_CONTRACT_PAGE);\ncontract_live = 0;\nlive_contract_version = 0u;\n}\nif (contract_live) {\nOta_Version_Heal(&soldier_kv, soldier_kv_mounted, live_contract_version);\ncurrent_contract_bytecode = (uint8_t*)MRUBY_CONTRACT_FLASH_ADDR;\n} else {\ncurrent_contract_bytecode = (uint8_t*)SOLDIER_EMBEDDED_CONTRACT;\n}\nfw_contract_report = Fw_Report_Compose(\nsoldier_kv_mounted,\nsoldier_kv_mounted ? Ota_Version_Load(&soldier_kv) : 0u,\ncontract_live,\nlive_contract_version,\nFIRMWARE_VERSION_ID);"); \
	        need(1, "if (mrb->exc) mrb->exc = NULL;\nContract_Fail_Add(&ota_vm_error_streak);\nif (Contract_Fail_Verdict((uint8_t)(current_contract_bytecode == (uint8_t*)MRUBY_CONTRACT_FLASH_ADDR), &ota_vm_error_streak)) {\nOta_Hal_Erase((void *)0, OTA_CONTRACT_PAGE);\nSoldier_Contract_Window(0u);\nNVIC_SystemReset();"); \
	        need(1, "void Write_OTA_Contract_To_Flash(const uint8_t *data, uint16_t size, uint32_t version)\n{\nota_vm_error_streak = 0;\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word());\n(void)Flash_Contract_Install(&g_ota_flash_ops, (void *)0, FLASH_PAGE_SIZE, &silken_flash_eccd_hits,\ndata, size, version, Ota_Write_May_Try, (void *)0);\n}"); \
	        need(1, "if (pvd_coma) return;\ncontract_window_open = 0u;\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word());"); \
	        need(1, ".contract_open = contract_window_open,"); need(1, ".vm_err_streak = ota_vm_error_streak,"); \
	        need(3, "ota_vm_error_streak = 0;"); \
	        need(1, "SET_BIT(PWR->CR1, PWR_CR1_DBP);\nTAMP->BKP0R |= CANARY_SHOTS_DR0_BITS;\nNVIC_SystemReset();"); need(1, ".canary_shots = canary_evt_shots,"); \
	        need(1, "HAL_Delay(random_jitter % TX_JITTER_MAX_MS);\n}\nif (canary_evt_shots > 0u) {\nuint8_t evt_plain[DEVICE_EVT_PACKET_SIZE];\nDevice_Event_Build(evt_plain, tree_did, DEVICE_EVT_CANARY_TRIP, 0u,\n(uint16_t)(CANARY_SHOTS_FULL + 1u - canary_evt_shots),\nvcap_voltage);\nHAL_CRYP_Encrypt(&hcryp, (uint32_t*)evt_plain, 4, (uint32_t*)encrypted_payload, 1000);\nHAL_Delay(Lora_Phy_Send(encrypted_payload, 16, LORA_PHY_PREAMBLE_SYMBOLS));\ncanary_evt_shots--;\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR0, Soldier_Dr0_Word());\n}\nif (has_mesh_relay) {"); \
	        need(1, "HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR10, soldier_ema.delta_t_x100);\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR12, EMA_Pack_Dr12(&soldier_ema));"); \
	        need(1, "uint32_t ema_meta = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR12);\nEMA_Restore(&soldier_ema, HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR10), ema_meta);"); \
	        need(1, "uint32_t current_time = Wall_Seconds_Now();\ndelta_t_seconds = Silken_Wake_Delta_Seconds(current_time, &last_wakeup_timestamp,\nDELTA_T_UNKNOWN_S,\nDELTA_T_MAX_PLAUSIBLE_S);\nuint16_t internal_temp = 0;\nuint16_t vcap_voltage = 0;\nSoldier_Adc_Power_Up();\nuint8_t temp_read_ok = Soldier_Adc_Read(ADC_CHANNEL_TEMPSENSOR, &internal_temp);\nuint16_t vrefint_raw = 0;\nconst uint8_t vrefint_read_ok = Soldier_Adc_Read(ADC_CHANNEL_VREFINT, &vrefint_raw);\nSoldier_Adc_Power_Down();\nif (vrefint_read_ok) {\nvcap_voltage = Adc_Vdda_Mv(vrefint_raw,\n*(volatile const uint16_t*)ADC_VREFINT_CAL_ADDR);\n}\nEMA_Feed(&soldier_ema, delta_t_seconds, vcap_voltage, DELTA_T_UNKNOWN_S);"); \
	        need(1, "uint16_t temp_vref_mv = Adc_Temp_Ref_Mv(vcap_voltage);\n#if FW2_CCM_ENABLED\nlora_payload[6] = (uint8_t)Adc_Temp_Wire_C(temp_read_ok,\nAdc_Temp_C(internal_temp, temp_vref_mv, *TEMPSENSOR_CAL1_ADDR, *TEMPSENSOR_CAL2_ADDR));\n#else\n(void)temp_read_ok;\nlora_payload[6] = (int8_t)Adc_Temp_C(internal_temp, temp_vref_mv,\n*TEMPSENSOR_CAL1_ADDR, *TEMPSENSOR_CAL2_ADDR);\n#endif"); \
	        need(1, "uint32_t dt_wire = (delta_t_seconds > 0xFFFFu) ? 0xFFFFu : delta_t_seconds;\nlora_payload[8] = (uint8_t)(dt_wire >> 8);\nlora_payload[9] = (uint8_t)(dt_wire & 0xFF);"); \
	        need(2, "#if !FW2_CCM_ENABLED\nif (lorenz_state_valid) {\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR16, float_to_uint32(lorenz_x));\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR17, float_to_uint32(lorenz_y));\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR18, float_to_uint32(lorenz_z));\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR19, LORENZ_STATE_MAGIC);\n}\n#endif"); \
	        need(1, "uint32_t lorenz_magic = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR19);\nif (lorenz_magic == LORENZ_STATE_MAGIC) {\nlorenz_x = uint32_to_float(HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR16));\nlorenz_y = uint32_to_float(HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR17));\nlorenz_z = uint32_to_float(HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR18));\nif (isfinite(lorenz_x) && isfinite(lorenz_y) && isfinite(lorenz_z)) {\nlorenz_state_valid = 1;\n} else {\nlorenz_state_valid = 0;\nlorenz_x = lorenz_y = lorenz_z = 0.0f;\n}\n}"); \
	        need(1, "static inline uint32_t float_to_uint32(float f) {\nuint32_t u;\nmemcpy(&u, &f, sizeof(u));\nreturn u;\n}\nstatic inline float uint32_to_float(uint32_t u) {\nfloat f;\nmemcpy(&f, &u, sizeof(f));\nreturn f;\n}"); \
	        need(1, "lora_payload[7] = Soldier_Acoustic_Wire_Value(acoustic_snapshot, time_uncertain);"); \
	        need(1, "if (wakeups_since_boot < 0xFFFFu) wakeups_since_boot++;\nif (wakeups_since_sync < 0xFFFFu) wakeups_since_sync++;\nif (wakeups_since_sync_request < 0xFFFFu) wakeups_since_sync_request++;"); \
	        need(1, "uint8_t time_uncertain = (soldier_unix_ts == 0u) ? 1u : 0u;\nuint8_t grace_hello = Soldier_Grace_Hello(soldier_unix_ts, wakeups_since_boot);\nuint8_t tx_deferred = Should_Defer_TX((int8_t)lora_payload[6], vcap_voltage) ? 1u : 0u;"); \
	        need(1, "lora_payload[10] &= ~PANIC_FLAG_BIT;\nif (tx_deferred) {\ngoto phase5_kenosis;\n}"); \
	        need(1, "if (grace_hello) {\nuint8_t hello_plain[SYNC_REQ_PACKET_SIZE];\nBuild_Time_Sync_Request_Payload(hello_plain, tree_did,\n0u , PANIC_TTL, vcap_voltage);\nHAL_CRYP_Encrypt(&hcryp, (uint32_t*)hello_plain, 4, (uint32_t*)encrypted_payload, 1000);\nHAL_Delay(Lora_Phy_Send(encrypted_payload, 16, LORA_PHY_PREAMBLE_SYMBOLS));\n} else {"); \
	        need(1, "if (Soldier_Should_Request_Time_Sync(soldier_unix_ts, wakeups_since_boot, wakeups_since_sync,\nsync_request_ever, wakeups_since_sync_request)) {\nuint8_t sync_plain[SYNC_REQ_PACKET_SIZE];\nBuild_Time_Sync_Request_Payload(sync_plain, tree_did,\nSoldier_Seconds_Since_Last_Sync(soldier_unix_ts, wakeups_since_sync),\nPANIC_TTL, vcap_voltage);\nHAL_CRYP_Encrypt(&hcryp, (uint32_t*)sync_plain, 4, (uint32_t*)encrypted_payload, 1000);\nHAL_Delay(Lora_Phy_Send(encrypted_payload, 16, LORA_PHY_PREAMBLE_SYMBOLS));\nwakeups_since_sync_request = 0;\nsync_request_ever = 1;\n}\n}\nif (vcap_voltage > VCAP_LISTEN_THRESHOLD) {"); \
	        need(1, "void OnRxDone(uint8_t *payload, uint16_t size, int16_t rssi, int8_t snr)\n{\nif (Lora_Phy_Rx_Crc_Failed(&hsubghz.ErrorCode)) return;\nif (size > 0 && size <= sizeof(incoming_lora_payload)) {\nmemcpy((void*)incoming_lora_payload, payload, size);\nincoming_lora_size = size;\nlora_rx_flag = 1;\n}\n}"); \
	        need(1, "lora_rx_flag = 0;\nLora_Phy_Listen(LORA_RX_TIMEOUT_MS);\nuint32_t rx_start_time = HAL_GetTick();\nwhile((HAL_GetTick() - rx_start_time) < LORA_RX_LOOP_MS) {\nif(lora_rx_flag == 1) {\nif (incoming_lora_size != 16) {\n#if DL_CCM_RX_ENABLED\nSoldier_Dl_Cmd_Receive((const uint8_t*)incoming_lora_payload,\nincoming_lora_size);\n#endif\nbreak;\n}\nuint16_t blocks = incoming_lora_size / 4;\nHAL_CRYP_Decrypt(&hcryp, (uint32_t*)incoming_lora_payload, blocks, (uint32_t*)decrypted_rx_payload, 1000);"); \
	        need(1, "#if FW20_MESH_RELAY_ENABLED\nif (beacon.beacon_ts != 0) {\nuint8_t relay_plain[SILKEN_BEACON_PLAINTEXT_SIZE];\nuint32_t relay_now = HAL_GetTick();\nBeaconRelayResult rr = Soldier_Try_Relay_Time_Beacon(\ndecrypted_rx_payload, g_node_role,\nrelay_now, relay_now,\nsoldier_kv_mounted ? &beacon_dedup : NULL,\nrelay_plain);\nif (rr == BEACON_RELAY_OK) {\nHAL_CRYP_Encrypt(&hcryp, (uint32_t*)relay_plain, 4,\n(uint32_t*)encrypted_payload, 1000);\nHAL_Delay(Lora_Phy_Send(encrypted_payload, SILKEN_BEACON_PLAINTEXT_SIZE,\nLORA_PHY_PREAMBLE_SYMBOLS));\nBeacon_Dedup_Mark(&beacon_dedup,\nBeacon_Dedup_Gen(beacon.beacon_ts));\n}\n}\n#endif\nbreak;\n}"); \
	        need(1, "if (decrypted_rx_payload[0] == OTA_MARKER || decrypted_rx_payload[0] == OTA_SEAL_MARKER) {\nuint16_t data_len = 0;\nif (Soldier_Ota_Accept(decrypted_rx_payload, incoming_lora_size, HAL_GetTick(),\n&soldier_kv, soldier_kv_mounted, &data_len) == OTA_FINALIZE_APPLY) {\nWrite_OTA_Contract_To_Flash(ota_buffer, data_len, received_ota_version);\nOta_Version_Commit(&soldier_kv, soldier_kv_mounted, received_ota_version);\nNVIC_SystemReset();\n}\n}"); \
	        need(1, "Radio.Standby();\nuint8_t req_payload[OTA_REQ_PACKET_SIZE] = {0};\nif (Soldier_Ota_Silent_Wakeup(tree_did, req_payload)) {\nuint8_t encrypted_req[OTA_REQ_PACKET_SIZE] = {0};\nHAL_CRYP_Encrypt(&hcryp, (uint32_t*)req_payload, 4,\n(uint32_t*)encrypted_req, 1000);\nHAL_Delay(Lora_Phy_Send(encrypted_req, OTA_REQ_PACKET_SIZE,\nLORA_PHY_PREAMBLE_SYMBOLS));\n}\n}\nphase5_kenosis:"); \
	        need(1, "Load_AES_Key();\nLoad_Broadcast_Key();\n#if !FW2_CCM_ENABLED\nLoad_Lorenz_Seed();\n#endif\nLoad_Ota_Seal_Pubkey();\nLoad_Node_Role();\nMX_CRYP_Init();"); \
	        need(1, "static void MX_CRYP_Init(void)\n{\nhcryp.Instance = AES;\n(void)Silken_Ecb128_Init(&hcryp, bcast_key);\n}"); \
	        need(1, "static void Derive_Cold_Start_State(float *x0, float *y0, float *z0)\n{\nconst uint32_t epoch_day = Silken_Cold_Start_Epoch_Day(Wall_Seconds_Now(), soldier_unix_ts,\nHAL_GetTick() - soldier_unix_ts_local_tick);\ndouble dx = 0.0, dy = 0.0, dz = 0.0;\nSilken_Derive_Initial_State(lorenz_seed, epoch_day, &dx, &dy, &dz);\n*x0 = (float)dx;\n*y0 = (float)dy;\n*z0 = (float)dz;\n}"); \
	        need(1, "if (!lorenz_state_valid) {\nif (lorenz_seed_valid) {\nDerive_Cold_Start_State(&lorenz_x, &lorenz_y, &lorenz_z);\nlorenz_state_valid = 1;\n}\n}\nif (lorenz_state_valid) {\nmrb_value args[9];\nargs[0] = mrb_float_value(mrb, (double)lorenz_x);\nargs[1] = mrb_float_value(mrb, (double)lorenz_y);\nargs[2] = mrb_float_value(mrb, (double)lorenz_z);\nargs[3] = mrb_fixnum_value((int8_t)lora_payload[6]);\nargs[4] = mrb_fixnum_value(time_uncertain ? 0 : lora_payload[7]);\nargs[5] = mrb_fixnum_value((mrb_int)delta_t_for_lorenz);\nargs[6] = mrb_fixnum_value((mrb_int)vcap_for_lorenz);\ndouble band[2];\nLorenz_Band_Args(LORENZ_DEFAULT_Z_MIN_X100, LORENZ_DEFAULT_Z_MAX_X100, band);\nargs[7] = mrb_float_value(mrb, band[0]);\nargs[8] = mrb_float_value(mrb, band[1]);"); \
	        need(1, "static void Load_AES_Key(void)\n{\nif (!Flash_Key_Read((const uint32_t *)FLASH_KEY_ADDR, FLASH_KEY_MAGIC, aes_key, FLASH_KEY_WORDS)) Error_Handler();\n}"); \
	        need(1, "static void Load_Broadcast_Key(void)\n{\nbcast_key_is_fallback = Flash_Key_Read_Or((const uint32_t *)FLASH_BCAST_KEY_ADDR, FLASH_BCAST_KEY_MAGIC, aes_key,\nbcast_key, FLASH_BCAST_KEY_WORDS);\n}"); \
	        need(1, "static void Load_Lorenz_Seed(void)\n{\nlorenz_seed_valid = Flash_Key_Read_Bytes((const uint32_t *)FLASH_SEED_ADDR, FLASH_SEED_MAGIC,\nlorenz_seed, FLASH_SEED_WORDS);\n}"); \
	        need(1, "static void Load_Ota_Seal_Pubkey(void)\n{\nota_seal_pubkey_valid = Flash_Key_Read_Bytes((const uint32_t *)FLASH_OTA_KEY_ADDR, FLASH_OTA_PUBKEY_MAGIC,\nota_seal_pubkey, FLASH_OTA_PUBKEY_WORDS);\n}"); \
	        need(1, "static void Load_Node_Role(void)\n{\ng_node_role = Flash_Node_Role(*(const uint32_t *)FLASH_ROLE_ADDR);\n}"); \
	        want = " | 0x57: encrypted_payload mesh_relay_payload encrypted_payload ccm_air encrypted_payload encrypted_payload | вухо: encrypted_payload encrypted_req panic_air encrypted_panic"; \
	        if (tx != want) { print "FAIL [SEC.21]: кадри Солдата за порядком main.c —" tx "; пін знає —" want ". Між hello чи телеметрією і вухом нового не став: він гине під відповіддю Королеви (гоча firmware #20)"; bad = 1 } \
	        if (np != 3) { print "FAIL [SEC.21]: залишок пострілів 0x57 міняють рядків " np + 0 ", має бути 3 (оголошення · відновлення з DR0 · сам постріл)"; bad = 1 } \
	        if (nccm != 4) { print "FAIL [FW.2]: Soldier_Build_CCM_LoRa_Packet у main.c — рядків " nccm + 0 ", пін знає чотири (прототип, телеметрія, паніка, тіло): новий кадр мусить мати Fc_Hiwater_Guard перед пакуванням"; bad = 1 } \
	        need(1, "uint32_t delta_t_for_lorenz = Silken_Wake_Lorenz_Delta_T(EMA_Is_Warmed_Up(&soldier_ema),\nEMA_Get_DeltaT_Sec(&soldier_ema),\nDELTA_T_UNKNOWN_S);\n#if !FW2_CCM_ENABLED\nuint16_t vcap_for_lorenz = EMA_Is_Warmed_Up(&soldier_ema) ? EMA_Get_Vcap_Mv(&soldier_ema)\n: 3300u;\n#endif\n#if FW2_CCM_ENABLED\nwire_ema_delta_t_s = (uint16_t)delta_t_for_lorenz;\nuint8_t ccm_pt[FW2_CCM_PLAINTEXT_LEN];\nconst uint8_t fc_degraded = (grace_hello || tx_deferred) ? 0u\n: Fc_Hiwater_Guard(&soldier_kv, soldier_kv_mounted, Load_Frame_Counter() + 1u, &fc_hiwater_cache);\nPack_CCM_Sensor_Payload(vcap_voltage, (int8_t)lora_payload[6],\nFw_Report_To_Ccm7(fw_contract_report),\n(uint16_t)dt_wire, 0u ,\n(uint8_t)(((DEFAULT_TTL & FW2_MESH_TTL_MASK) << FW2_MESH_TTL_SHIFT) |\n(FIRMWARE_VERSION_ID & FW2_MESH_FW_NIBBLE_MASK)),\n(uint16_t)FW2_VOC_MV_UNKNOWN,\nPack_FW2_Diag(soldier_reset_cause, time_uncertain,\n0u , fc_degraded),\n(grace_hello || tx_deferred)\n? (uint8_t)FW2_VPD_INDEX_NONE\n: Bme280_Sense_Vpd_Index(&g_bme280_ops, &hi2c_sense,\nBme280_Hal_Power) ,\nwire_ema_delta_t_s ,\nccm_pt);\n#endif"); \
	        need(1, "Ccm_Pt_Set_Status(ccm_pt, lora_payload[10]);\nif (Soldier_Build_CCM_LoRa_Packet(tree_did, ccm_pt,\nSoldier_Pack_Gossip_Ts_Byte(soldier_unix_ts),\nccm_air) == HAL_OK) {\nHAL_Delay(Lora_Phy_Send(ccm_air, FW2_CCM_AIR_PACKET_LEN, LORA_PHY_PREAMBLE_SYMBOLS));\ntelemetry_sent = 1u;\n}"); \
	        need(1, "tree_did = Did_Derive_From_Uid(*(uint32_t*)(0x1FFF7590),\n*(uint32_t*)(0x1FFF7594),\n*(uint32_t*)(0x1FFF7598));\n#if FLASH_KV_BASE_ENABLED\nsoldier_kv_mounted = FlashKv_Mount(&soldier_kv, &soldier_kv_ops, NULL,\nFLASH_KV_PAGE_DWS);\n#endif\n#if FW20_MESH_RELAY_ENABLED\nif (soldier_kv_mounted) {\nBeacon_Dedup_Load(&soldier_kv, &beacon_dedup);\n}\n#endif\n#if FW2_CCM_ENABLED\nif (soldier_kv_mounted) {\nfc_hiwater_cache = Fc_Hiwater_Load(&soldier_kv);\n}\n#endif"); \
	        need(1, "static uint32_t Load_Frame_Counter(void)\n{\nuint32_t packed = HAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR15);\nuint32_t fc = Unpack_FW2_Frame_Counter(packed);\nif (fc == 0) {\n#if FW2_CCM_ENABLED\nuint32_t floor_fc = fc_hiwater_cache;\nif (floor_fc != 0 && soldier_kv_mounted &&\nFc_Hiwater_Advance(&soldier_kv, Fc_Hiwater_Target(floor_fc),\n&fc_hiwater_cache)) {\nfc = floor_fc;\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR15, Pack_FW2_Frame_Counter(fc));\nreturn fc;\n}\n#endif\nuint32_t hrng_word = 0;\nfor (int i = 0; i < 3 && hrng_word == 0; i++) {\nif (HAL_RNG_GenerateRandomNumber(&hrng, &hrng_word) != HAL_OK) hrng_word = 0;\n}\nif (hrng_word == 0) hrng_word = tree_did ^ HAL_GetTick();\nfc = Reseed_FW2_Frame_Counter(hrng_word);\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR15, Pack_FW2_Frame_Counter(fc));\n}\nreturn fc;\n}"); \
	        need(1, "static void Save_Frame_Counter(uint32_t fc_24bit)\n{\nHAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR15, Pack_FW2_Frame_Counter(fc_24bit));\n}\nint Soldier_Build_CCM_LoRa_Packet(\nuint32_t did, const uint8_t pt[FW2_CCM_PLAINTEXT_LEN], uint8_t gossip_ts_lsb,\nuint8_t out_packet[FW2_CCM_AIR_PACKET_LEN])\n{\nuint32_t fc = Load_Frame_Counter();\nuint32_t next_fc;\nif (!Fw2_Next_Frame_Counter(fc, &next_fc)) return HAL_ERROR;\nuint8_t nonce[FW2_CCM_NONCE_LEN];\nBuild_CCM_Nonce(did, next_fc, nonce);\nBuild_CCM_AAD(did, gossip_ts_lsb, next_fc, out_packet);\nHAL_StatusTypeDef status = Silken_Ccm_Run(&hcryp, aes_key, 1, nonce, out_packet, FW2_CCM_AAD_LEN,\npt, &out_packet[FW2_CCM_AAD_LEN], FW2_CCM_PLAINTEXT_LEN,\n&out_packet[FW2_CCM_AAD_LEN + FW2_CCM_PLAINTEXT_LEN]);\nMX_CRYP_Init();\nif (status != HAL_OK) {\nreturn HAL_ERROR;\n}\nSave_Frame_Counter(next_fc);\nreturn HAL_OK;\n}"); \
	        need(1, "#if FW2_CCM_ENABLED\nif (soldier_kv_mounted) {\nuint32_t fc_now = Unpack_FW2_Frame_Counter(\nHAL_RTCEx_BKUPRead(&hrtc, RTC_BKP_DR15));\nif (fc_now != 0 && Fc_Hiwater_Should_Advance(fc_hiwater_cache, fc_now + 1u)) {\n(void)Fc_Hiwater_Advance(&soldier_kv, Fc_Hiwater_Target(fc_now), &fc_hiwater_cache);\n}\n}\n#endif\n#if FW20_MESH_RELAY_ENABLED\nif (soldier_kv_mounted) {\nBeacon_Dedup_Persist(&soldier_kv, &beacon_dedup);\n}\n#endif\n#if FLASH_KV_BASE_ENABLED\nif (soldier_kv_mounted && FlashKv_NeedsCompact(&soldier_kv, 8)) {\nFlashKv_Compact(&soldier_kv);\n}\n#endif"); \
	        need(1, "const uint8_t fc_degraded = Fc_Hiwater_Guard(&soldier_kv, soldier_kv_mounted,\nLoad_Frame_Counter() + 1u, &fc_hiwater_cache);\nPack_CCM_Panic_Payload(Fw_Report_To_Ccm7(fw_contract_report), panic_mesh_ctrl,\nPack_FW2_Diag(soldier_reset_cause,\n(soldier_unix_ts == 0u) ? 1u : 0u,\n0u , fc_degraded),\npanic_pt);\nint panic_built = Soldier_Build_CCM_LoRa_Packet(tree_did, panic_pt,"); \
	        exit bad }' ../soldier/main.c
# [FW.46] Регенерація .ioc зберігає лише свої мітки USER CODE, решту main.c пише наново — тож кожна мітка парна й відома
# генераторові, а поза ними стоїть лише те, що він відтворить сам: дескриптори, прототипи й виклики MX_*_Init, кістяк
# main(), Error_Handler. Тіла, які він додасть за main(), пропускаємо цілком, але мітки в них судимо: наш код ляже й туди.
# Функцію, чиє тіло стоїть у нашій мітці, генератор не видасть (дві дефініції не зібрались би), тож її прототип і виклик — теж
# наші й стоять у мітках. Останнім (-) — таке тіло, яким його пише CubeMX для RTC модуля LoRa-E5: на ньому сторож мовчить.
# Стеля: форма імені. Дескриптор судимо лише за нею — його втрату назве збірка.
	@printf '%s\n' 'static void MX_RTC_Init(void)' '{' '  /* USER CODE BEGIN RTC_Init 0 */' '  /* USER CODE END RTC_Init 0 */' \
	    '  /* USER CODE BEGIN RTC_Init 1 */' '  /* USER CODE END RTC_Init 1 */' '  hrtc.Instance = RTC;' \
	    '  if (HAL_RTC_Init(&hrtc) != HAL_OK)' '  {' '    Error_Handler();' '  }' \
	    '  /* USER CODE BEGIN Check_RTC_BKUP */' '  /* USER CODE END Check_RTC_BKUP */' \
	    '  /* USER CODE BEGIN RTC_Init 2 */' '  /* USER CODE END RTC_Init 2 */' '}' \
	| awk 'BEGIN { G = "(SystemClock_Config|PeriphCommonClock_Config|MX_[A-Z0-9]+(_UART)?_Init)"; \
	              K = "^(Header|Includes|PTD|PD|PM|PV|PFP|Init|SysInit|WHILE|[0-4]|6|Error_Handler_Debug|[A-Za-z0-9_]+_Init[ _][0-2]|Check_RTC_BKUP)$$" } \
	  function shut() { if (u != "") { print "FAIL [FW.46]: мітка USER CODE без END, " f ": " u; bad = 1 } u = "" } \
	  function fn(s) { sub(/[(].*/, "", s); sub(/.* /, "", s); return FILENAME " " s } \
	  FNR == 1 { shut(); f = FILENAME; b = m = 0 } \
	  /USER CODE (BEGIN|END) / { n = $$0; sub(/.*USER CODE (BEGIN|END) /, "", n); sub("[ \t]*[*]/.*", "", n); e = $$0 ~ /USER CODE END /; \
	    if (e ? n != u : (u != "" || n !~ K)) { print "FAIL [FW.46]: мітка USER CODE без пари або невідома генераторові, " FILENAME ":" FNR ": " n; bad = 1 } \
	    u = e ? "" : n; next } \
	  u != "" { if ($$0 ~ "^(static )?void " G "[(]void[)]$$") own[fn($$0)] = 1; next } \
	  { c = $$0; gsub("/[*][^*]*[*]+([^/*][^*]*[*]+)*/", "", c); sub("//.*", "", c); gsub(/[ \t]+/, " ", c); gsub(/^ | $$/, "", c) } \
	  m { if (index(c, "*/")) m = 0; next } substr(c, 1, 2) == "/*" { m = 1; next } \
	  b { if ($$0 ~ /^}/) b = 0; next } \
	  c ~ "^(static )?void " G "[(]void[)]$$" || c ~ /^void assert_failed[(]/ { b = 1; next } \
	  c == "" || c == "{" || c == "}" || c == "#include \"main.h\"" || c == "#ifdef USE_FULL_ASSERT" || c == "#endif" { next } \
	  c == "int main(void)" || c == "void Error_Handler(void)" || c == "HAL_Init();" || c ~ /^[A-Z0-9]+_HandleTypeDef h[a-z0-9_]+;$$/ { next } \
	  c ~ "^" G "[(][)];$$" || c ~ "^(static )?void " G "[(]void[)];$$" { gen[fn(c)] = FILENAME ":" FNR ": " c; next } \
	  { print "FAIL [FW.46]: код поза мітками USER CODE — регенерація .ioc його зітре, " FILENAME ":" FNR ": " c; bad = 1 } \
	  END { shut(); for (i in gen) if (i in own) { print "FAIL [FW.46]: тіло цієї функції наше, тож генератор її не видасть, а цей рядок поза мітками зітре, " gen[i]; bad = 1 } \
	        exit bad }' ../soldier/main.c ../queen/main.c -

ota_seal: $(BINDIR)/test_ota_seal
	@./$(BINDIR)/test_ota_seal

bio_contract: $(BINDIR)/test_bio_contract
	@./$(BINDIR)/test_bio_contract

logmel: $(BINDIR)/test_logmel
	@./$(BINDIR)/test_logmel

# [FW.4] Generated INT8 acoustic model — Run_Inference vs silken_ml golden vectors.
audio_model: $(BINDIR)/test_audio_model
	@./$(BINDIR)/test_audio_model

$(BINDIR)/test_audio_model: test_audio_model.c ../soldier/silken_net_audio_model.h silken_net_audio_model_golden.h
	$(CC) $(CFLAGS) -o $@ test_audio_model.c -lm

# [FW.14] Друга половина — фатальна помилка кінчається скидом, а не вічним циклом, в ОБОХ main.c, яких
# host не компілює: Load_AES_Key кличе Error_Handler до пса, тож цикл — це плата, яку оживить лише людина.
encryption: $(BINDIR)/test_encryption
	@./$(BINDIR)/test_encryption
	@awk '/^void Error_Handler\(void\)$$/ { b = 1; next } \
	  b && /while *\(1\)|for *\(;;\)/ { print "FAIL [FW.14]: вічний цикл в Error_Handler — " FILENAME ":" FNR; bad = 1 } \
	  b && /^ *NVIC_SystemReset\(\);/ { n++ } \
	  b && /^}/ { b = 0 } \
	  END { if (n != 2) { print "FAIL [FW.14]: скидів в Error_Handler — " n + 0 ", чекаю два (Солдат і Королева)"; bad = 1 } \
	        exit bad }' ../soldier/main.c ../queen/main.c

seed_derivation: $(BINDIR)/test_seed_derivation
	@./$(BINDIR)/test_seed_derivation

# [FW.16 · FW.2] Прохід CRYP (cryp_hal.h) лишає блок у режимі й із ключем виклику, а host main.c не
# компілює — тож текстом: наступний оператор після кожного проходу повертає амбієнтний ECB.
ccm: $(BINDIR)/test_ccm
	@./$(BINDIR)/test_ccm
	@awk 'FNR == 1 { w = ""; o = 0 } \
	  { c = $$0; sub("//.*", "", c); gsub(/^[ \t]+|[ \t]+$$/, "", c) } \
	  c == "" || c == "}" { next } \
	  w != "" && !o { if (c != w) { print "FAIL [FW.16 · FW.2]: після проходу CRYP не одразу " w " — " FILENAME ":" FNR ": " c; bad = 1 } w = "" } \
	  c ~ /(Silken_Ccm_Run|Dl_Ccm_Open)\(/ { w = "MX_CRYP_Init();"; o = 1; n++ } \
	  c ~ /Silken_Cbc256_Run\(/ { w = "Restore_ECB_Mode();"; o = 1; n++ } \
	  o && c ~ /;$$/ { o = 0 } \
	  END { if (n != 5) { print "FAIL [FW.16 · FW.2]: проходів CRYP у main.c — " n + 0 ", пін знає пʼять (Солдат: аплінк і команда; Королева: конверт, команда, розбір)"; bad = 1 } \
	        exit bad }' ../soldier/main.c ../queen/main.c

downlink_ccm: $(BINDIR)/test_downlink_ccm
	@./$(BINDIR)/test_downlink_ccm

selftest: $(BINDIR)/test_ccm_selftest
	@./$(BINDIR)/test_ccm_selftest

sym_selftest: $(BINDIR)/test_sym_selftest
	@./$(BINDIR)/test_sym_selftest

# [FW.2] Queen RX-маршрутизація + 31B CoAP-запис — pure байти, без OpenSSL.
rx_route: $(BINDIR)/test_queen_rx_route
	@./$(BINDIR)/test_queen_rx_route

# [ARCH.34] Helium SOS pure-половина: wire-парність з HeliumSosWorker + тригер.
helium: $(BINDIR)/test_helium_sos
	@./$(BINDIR)/test_helium_sos

# [ARCH.34] owned таймер-движок + systime під vendored LoRaMac-node.
soft_timer: $(BINDIR)/test_soft_timer
	@./$(BINDIR)/test_soft_timer

# [ARCH.34] host-smoke СПРАВЖНЬОГО LoRaMac-node на стаб-радіо: adapter-епізод
# TX'ить криптографічно валідний JoinRequest (MHDR/23B/DevNonce-монотонність).
helium_mac_smoke: $(BINDIR)/test_helium_mac_smoke
	@./$(BINDIR)/test_helium_mac_smoke

at_engine: $(BINDIR)/test_at_engine
	@./$(BINDIR)/test_at_engine

uart_ring: $(BINDIR)/test_uart_rx_ring
	@./$(BINDIR)/test_uart_rx_ring

flash_kv: $(BINDIR)/test_flash_kv $(BINDIR)/test_flash_kv_model
	@./$(BINDIR)/test_flash_kv
	@./$(BINDIR)/test_flash_kv_model

flash_ring: $(BINDIR)/test_flash_ring
	@./$(BINDIR)/test_flash_ring

# [ARCH.35 · FW.2] Кеш Королеви ⟷ кільце у флеші, наскрізь — cifo_ring.h; місця виклику в main.c тримає ціль queen.
cifo_ring: $(BINDIR)/test_cifo_ring
	@./$(BINDIR)/test_cifo_ring

flash_ota: $(BINDIR)/test_flash_ota
	@./$(BINDIR)/test_flash_ota

# [FW.70] сторінковий журнал логера П3 (внутрішня Flash mini; pure, ops-шов)
logger_journal: $(BINDIR)/test_logger_journal
	@./$(BINDIR)/test_logger_journal

# [FW.70] зчитувач журналу (scripts/bench/08_logger_readout.py) проти СПРАВЖНЬОГО виводу консолі:
# його самотест + два візити до дерева, надруковані кодом прошивки (logger_readout_parity.py).
# Лише stdlib; потрібен python3 ≥ 3.10.
PYTHON ?= python3
logger_readout: $(BINDIR)/test_logger_journal
	@$(PYTHON) ../scripts/bench/08_logger_readout.py --selftest
	@$(PYTHON) logger_readout_parity.py ./$(BINDIR)/test_logger_journal ../scripts/bench/08_logger_readout.py

# [FW.49 · FW.70] від чого йде годинник логера — кварц чи LSI (rtc_source.h); руки судить віртуальна плата.
# Далі — негативна збірка: блок гейтів логера в main.c мусить впасти на кожній забороненій парі й зібратись на дозволеній.
LOGGER_GATES = sed -n '/^\#ifndef FW70_LOGGER_ENABLED/,/^\#if FW2_CCM_ENABLED || defined(BME280_SELFTEST)/p' ../soldier/main.c \
	| sed '$$d' | $(CC) -E -x c -DFW70_LOGGER_ENABLED=1
rtc_source: $(BINDIR)/test_rtc_source
	@./$(BINDIR)/test_rtc_source
	@$(LOGGER_GATES) -DFW70_LOGGER_CYCLE_ENABLED=1 -DFW70_LOGGER_LSE_ENABLED=1 - >/dev/null \
	  || { echo "❌ гейти логера: кварц із циклом мусить збиратись"; exit 1; }
	@for bad in '-DFW70_LOGGER_LSE_ENABLED=1' '-DFW70_LOGGER_CYCLE_ENABLED=1 -DFW54_STANDBY_ENABLED=1' '-DFW70_LOGGER_CYCLE_ENABLED=1 -UFW70_LOGGER_ENABLED'; do \
	  if $(LOGGER_GATES) $$bad - >/dev/null 2>&1; then echo "❌ гейти логера: «$$bad» мусить падати на #error"; exit 1; fi; done
	@echo "  гейти логера: заборонені пари не збираються"

# [FW.70 · HW.54] стендовий скрипт KTR (scripts/bench/07_ktr_stand.py): самотест порівняння візиту з днем монтажу, а цикл `run`
# розмовляє трубою з консоллю образу (`test_logger_journal --console-serve`); CSV звіряється з відданим швом measure.
ktr_stand: $(BINDIR)/test_logger_journal
	@$(PYTHON) ../scripts/bench/07_ktr_stand.py --selftest
	@$(PYTHON) ktr_stand_parity.py ./$(BINDIR)/test_logger_journal ../scripts/bench/07_ktr_stand.py

# [HW.57] генератор профілю стенда холодного першого кадру (scripts/bench/09_cold_frame_profile.py,
# MicroPython на RP2040): суха репетиція з заглушками machine/onewire/ds18x20 — порядок пінів,
# тривалості проти присуду, сторож, зависання. Рівні струму й фронт судить стенд, не ця ціль.
cold_frame:
	@$(PYTHON) cold_frame_profile_check.py ../scripts/bench/09_cold_frame_profile.py

# [HW.54] обробка сеансу калібрування TMAG3001A1 (scripts/bench/10_dendro_cal.py): на моделі шкали —
# скільки з правила Б з'їдає сама методика, і чи критерії А · Б · В червоніють на підсаджених вадах.
dendro_cal:
	@$(PYTHON) ../scripts/bench/10_dendro_cal.py --selftest

# [HW.54] ритм датчика пілота проти TOMST (scripts/bench/11_tomst_rhythm.py): межі ⚖️ 2026-12-23 по обидва
# боки кожної, форми файлів Lolly, одиниця показу, зведення годинника за температурою. Лише stdlib.
tomst_rhythm:
	@$(PYTHON) ../scripts/bench/11_tomst_rhythm.py --selftest

# [HW.54] нуль рами пілота (scripts/bench/12_frame_zero.py): мкм на градус за кожну холодну ніч — на рядах, де відповідь
# видно на папері, і на рамі, зібраній із деталей, яка формули скрипта не знає. Розбір CSV бере з 11, найменші квадрати —
# з 10, тож зміна там судиться й тут. Лише stdlib.
frame_zero:
	@$(PYTHON) ../scripts/bench/12_frame_zero.py --selftest

# [HW.54] графік сторінки вересня (scripts/bench/13_september_chart.py): тиша кожного приладу — своя, міліметр різниці
# завдовжки як міліметр росту, не міряне так і написано. Вікно й розбір приїздів бере з 11. Лише stdlib.
september_chart:
	@$(PYTHON) ../scripts/bench/13_september_chart.py --selftest

# [FW.46] самоперевірки стендових скриптів без заліза: 02_selftest_attest.py (парсер nm/-r32 і вердикти),
# 03_power_profile.py (розбиття на сплески для E_cycle і форма CSV), 04_lse_drift.py (дата з DR, фіт ppm),
# 05_parity_dump.py (збирач раунду, вердикт на порожній множині) і 06_uart_dma_ears.py (фази на підставному
# кільці, коди виходу). Усі перший прогін на кремнії мають у bench-день, тож логіку, яку можна судити без
# плати, судить ця ціль.
bench_selfcheck:
	@$(PYTHON) ../scripts/bench/02_selftest_attest.py --self-check
	@$(PYTHON) ../scripts/bench/03_power_profile.py --self-check
	@$(PYTHON) ../scripts/bench/04_lse_drift.py --self-check
	@$(PYTHON) ../scripts/bench/05_parity_dump.py --self-check
	@$(PYTHON) ../scripts/bench/06_uart_dma_ears.py --self-check

pot_dendro: $(BINDIR)/test_pot_dendro
	@./$(BINDIR)/test_pot_dendro

# [FW.70 · ARCH.28] Стенд обривів запису Flash: тисячі обривів поспіль на мокі, що рветься посеред операції.
torn_bench: $(BINDIR)/test_torn_bench
	@./$(BINDIR)/test_torn_bench

pull_mac: $(BINDIR)/test_pull_mac
	@./$(BINDIR)/test_pull_mac

attest: $(BINDIR)/test_queen_attest
	@./$(BINDIR)/test_queen_attest

bme280: $(BINDIR)/test_bme280
	@./$(BINDIR)/test_bme280

ds18b20: $(BINDIR)/test_ds18b20
	@./$(BINDIR)/test_ds18b20

key_ratchet: $(BINDIR)/test_key_ratchet
	@./$(BINDIR)/test_key_ratchet
	@if grep -nE '^[^/*]*Key_Ratchet_Advance\(' ../soldier/main.c; then \
	  echo "FAIL [FW.17]: голий Key_Ratchet_Advance( у Солдаті — ротація лише через Key_Ratchet_Commit (версія ПЕРШ за ключ)"; \
	  exit 1; \
	fi

cmd_queue: $(BINDIR)/test_soldier_cmd_queue
	@./$(BINDIR)/test_soldier_cmd_queue

tdma: $(BINDIR)/test_tdma_schedule
	@./$(BINDIR)/test_tdma_schedule

cad: $(BINDIR)/test_cad_sniff
	@./$(BINDIR)/test_cad_sniff

# [FW.61] Друга половина — носій ДИСЦИПЛІНИ, а не тест шва: кожен кадр обох
# вузлів іде через `Lora_Phy_Send`, що повертає, скільки радіо ним ще зайняте.
# Голий `Radio.Send(` у main.c = кадр без очікування кінця ефіру (гоча #20).
# ⚠️ Стеля: рядок, де `Radio.Send(` стоїть ПІСЛЯ `/` чи `*` (коментар — або
# код із множенням/кастом раніше в тому ж рядку), шаблон пропускає.
lora_phy: $(BINDIR)/test_lora_phy
	@./$(BINDIR)/test_lora_phy
	@if grep -nE '^[^/*]*Radio\.Send\(' ../soldier/main.c ../queen/main.c; then \
	  echo "FAIL [FW.61]: голий Radio.Send( — кадр мусить іти через Lora_Phy_Send і чекати свого ефіру"; \
	  exit 1; \
	fi
	@if grep -nE '^[^/*]*Radio\.Rx\(' ../soldier/main.c ../queen/main.c; then \
	  echo "FAIL [FW.61]: голий Radio.Rx( — слухати лише через Lora_Phy_Listen, інакше приймач глухий до кадрів, довших за власний останній"; \
	  exit 1; \
	fi

# [FW.61] Лімітер робочого циклу TX Королеви — ≤ 1 % ефіру в будь-яку годину.
tx_duty: $(BINDIR)/test_tx_duty
	@./$(BINDIR)/test_tx_duty

# [FW.54] рішення «пробудження зі Standby ⊥ холодний старт» + порядок входу в Standby (pure, ops-шов)
# [FW.54] Друга половина — носій ДИСЦИПЛІНИ: радіо спить на КОЖНОМУ шляху в кенозис.
# Set_Sleep радіо приймає ЛИШЕ зі Standby (RM0461 Rev 11 §4.8.3), тож: приймач, запущений
# `Lora_Phy_Listen(` чи `Radio.StartCad(`, до `phase5_kenosis:` гасить `Radio.Standby();`; перший
# оператор після мітки — `Radio.Sleep();`; між ним і входом у STOP2 (обидві гілки — і Standby-
# гейт, і відвантажена) жодного виклику `Radio.*` чи `Lora_Phy_*`; PVD-колбек перед своїм сном
# робить `Radio.Standby();` → `Radio.Sleep();`. Без цього мороз, низький vcap і зойк OTA
# засинали з радіо в STDBY_RC (0.7 мА), а звичайний шлях — із живим приймачем (4.82 мА).
# ⚠️ Стеля: читає текст `main.c` — виклик радіо всередині іншої функції чи пізнє
# переривання радіо після сну (IRQ-глю — board-freeze) шаблон не бачить.
# [FW.54 · FW.70] Четверта половина — аналог АЦП (гоча firmware #32). Stop 2 скидає АЦП
# (RM0461 §5.4.9), а регулятор і TSEN/VREFEN, лишені ввімкненими, можуть текти в сні, тож:
# `Soldier_Adc_Power_Up` і `Soldier_Adc_Power_Down` — рівно по одній дефініції, а тіла — РІВНО
# такі оператори, по одному на рядок: HAL_ADC_Init → калібрування → шляхи TSEN+VREFEN → пауза ≥ 1
# мс; HAL_ADC_DeInit (він і знімає засувку помилки HAL). `hadc` — лише в Soldier_Adc_Read,
# Logger_Adc_Sum і цих тілах: поза дужкою АЦП без такту, читання відмовляє й засуває
# ручку на наступний цикл. Логер пілота (FW.70) тримає дужку у вимірі: Logger_Measure — рівно
# Power_Up → PotDendro_Sense → Power_Down, єдиний виклик PotDendro_Sense, без розгалужень перед ним; сума вибірок —
# лише через Pot_Hal_Sum, калібрування — лише в дужці. Перший оператор Logger_Boot — Power_Down,
# а сам він — перший під своїм `#if` у main(), після єдиного MX_ADC_Init: у межах того `#if`
# аналог погашено, за ним — знову живий (інші образи Logger_Boot не мають). Так стенд (`M`) і
# цикл на дереві міряють одним шляхом, з тим самим калібруванням перед кожним виміром. Аналог живий від `MX_ADC_Init();` і від `Soldier_Adc_Power_Up();` до
# `Soldier_Adc_Power_Down();` (обидва виклики — не під `#if`), і в цьому стані жодного входу в сон
# (WFI/WFE · Sleep · Stop 0/1/2 · Standby · sleep-on-exit · `goto phase5_kenosis` · сама мітка);
# кожен `Soldier_Adc_Read(` — у дужці, а дужка — пряма лінія без розгалужень і препроцесора.
# Судить код рядка без `//` і однорядкових `/* */`. ⚠️ Стеля: текст, не потік керування;
# багаторядковий `/* … */` шаблон за коментар не має (закоментована стара копія тіла дає червоне
# «дві дефініції»); PVD-кому, що перервала б дужку посередині (рятівник зі скидом), не бачить;
# хелпер, що кличе `Soldier_Adc_Read(`, червоний, навіть якщо кличуть його лише в дужці. Змінюєш
# дужку — змінюй і цей пін: він пінить її тіла дослівно.
# [FW.54 · FW.49 · HW.32] П'ята половина — що Stop 2 скидає чи застигає (гоча firmware #33): вхід у
# STOP2 рівно один, і перші два рядки після нього — HAL_ResumeTick, тоді Silken_Rtc_Resync (тіньові
# регістри календаря застигли — RM0461 §30, RSF); далі у вікні до його `#endif` — безумовно, без
# розгалужень і радіо до MX_SUBGHZ_Init: RNG,
# AES-такт ДО HAL_CRYP_Init (з READY MspInit не біжить), CRYP, SUBGHZ (з ручки в READY — SPI радіо
# без скиду радіо) і шина BME280 під `#if BME280_GLUE_ENABLED`; на старті перше за
# MX_*_Init, що йдуть за MX_RTC_Init, — теж Silken_Rtc_Resync, тіло якого пінене дослівно; у PVD-колбеку, що будить і зі STOP2,
# рядок одразу перед Radio.Standby — безумовний MX_SUBGHZ_Init. АЦП вертає дужка Фази 1. ⚠️ Стеля: інвентар названо руками —
# нова периферія в циклі приходить сюди разом зі своїм рядком; читає лише main.c, тож сон циклу
# логера, якщо він житиме поза ним, цей пін не судить (його обов'язки — нога циклу 00_07 FW.70).
# [FW.66 (Б) · S5] Третя половина — проводка маркера пробудження, якої host не компілює: вхід у
# Standby лише через Standby_Enter_Hw (тобто через Silken_Standby_Enter, що пише маркер першим
# кроком), маркер — безумовне тіло Standby_Write_Wake_Marker в DR7, одне читання DR7 — аргумент
# рішення пробудження, і одразу після нього гасіння (маркер одноразовий). Стеля та сама: текст,
# не семантика; ECB-збірку з FW54_STANDBY_ENABLED=1 не компілює жоден ARM-лейн.
standby_wake: $(BINDIR)/test_standby_wake
	@./$(BINDIR)/test_standby_wake
	@awk '/^[ \t]*(Lora_Phy_Listen|Radio\.StartCad)\(/ { r = 1 } \
	  /^[ \t]*Radio\.Standby\(\);/ { r = 0 } \
	  /^[ \t]*phase5_kenosis:/ { if (r) { print "FAIL [FW.54]: на вході у Фазу 5 приймач живий — Set_Sleep радіо приймає лише зі Standby"; bad = 1 } f = 1; next } \
	  f == 1 && /^[ \t]*\/\// { next } \
	  f == 1 && /^[ \t]*$$/ { next } \
	  f == 1 { if ($$0 !~ /^[ \t]*Radio\.Sleep\(\);/) { print "FAIL [FW.54]: перший оператор після phase5_kenosis: — не Radio.Sleep(): " $$0; bad = 1 } f = 2; next } \
	  f == 2 && /^[ \t]*Soldier_Stop2_Enter\(\);/ { f = 3 } \
	  f == 2 && /^[^\/]*(Lora_Phy_[A-Za-z_]+|Radio\.[A-Za-z]+)\(/ { print "FAIL [FW.54]: радіо будять після сну Фази 5, рядок " NR ": " $$0; bad = 1 } \
	  /^void HAL_PWR_PVDCallback/ { p = 1; ps = 0 } \
	  p == 1 && /^[ \t]*Radio\.Standby\(\);/ { ps = 1 } \
	  p == 1 && /^[ \t]*Radio\.Sleep\(\);/ { if (!ps) { print "FAIL [FW.54]: PVD-колбек присипляє радіо без Radio.Standby() перед тим"; bad = 1 } p = 2 } \
	  p == 1 && /(Silken_Standby_Enter|HAL_PWREx_EnterSTOP2Mode|Soldier_Stop2_Enter|Soldier_Stop2_Prepare)\(/ { print "FAIL [FW.54]: PVD-колбек входить у сон до Radio.Sleep()"; bad = 1; p = 3 } \
	  p == 1 && /^}/ { print "FAIL [FW.54]: PVD-колбек закінчився без Radio.Sleep()"; bad = 1; p = 3 } \
	  END { if (f < 3) { print "FAIL [FW.54]: немає ланцюга phase5_kenosis: → Radio.Sleep() → вхід у STOP2"; bad = 1 } \
	        if (p == 0) { print "FAIL [FW.54]: не знайдено HAL_PWR_PVDCallback"; bad = 1 } \
	        exit bad }' ../soldier/main.c
	@awk 'BEGIN { B = "(^|[^A-Za-z0-9_])(if|for|while|switch|goto|return|break|continue)([^A-Za-z0-9_]|$$)"; \
	              S = "(__WFI|__WFE|HAL_PWREx_EnterSTOP[0-2]Mode|HAL_PWR_EnterSTOPMode|HAL_PWR_EnterSLEEPMode|HAL_PWR_EnterSTANDBYMode|Silken_Standby_Enter|Soldier_Stop2_Enter|HAL_PWR_EnableSleepOnExit)[(]"; \
	              U[0] = "^[ \t]*[(]void[)]HAL_ADC_Init[(]&hadc[)];[ \t]*$$"; \
	              U[1] = "^[ \t]*[(]void[)]HAL_ADCEx_Calibration_Start[(]&hadc[)];[ \t]*$$"; \
	              U[2] = "^[ \t]*LL_ADC_SetCommonPathInternalCh[(]__LL_ADC_COMMON_INSTANCE[(]hadc[.]Instance[)], LL_ADC_PATH_INTERNAL_TEMPSENSOR [|] LL_ADC_PATH_INTERNAL_VREFINT[)];[ \t]*$$"; \
	              U[3] = "^[ \t]*HAL_Delay[(][1-9][0-9]*[)];[ \t]*$$"; \
	              D0 = "^[ \t]*[(]void[)]HAL_ADC_DeInit[(]&hadc[)];[ \t]*$$"; \
	              L[0] = "^[ \t]*Soldier_Adc_Power_Up[(][)];[ \t]*$$"; \
	              L[1] = "^[ \t]*PotDendro_Sense[(]&logger_pot_ops, NULL, &pr[)];[ \t]*$$"; \
	              L[2] = "^[ \t]*Soldier_Adc_Power_Down[(][)];[ \t]*$$" } \
	  { c = $$0; gsub("/[*][^*]*[*]+([^/*][^*]*[*]+)*/", "", c); sub("//.*", "", c) } \
	  c ~ /^[ \t]*#[ \t]*if/ { dep++ } \
	  c ~ /^[ \t]*#[ \t]*endif/ { dep-- } \
	  /^static void Soldier_Adc_Power_Up\(void\)[ \t]*$$/ { bu = 1; su = 0; nu++; next } \
	  /^static void Soldier_Adc_Power_Down\(void\)[ \t]*$$/ { bd = 1; d1 = 0; nd++; next } \
	  /^static (uint8_t Soldier_Adc_Read|int Logger_Adc_Sum)\(.*\)[ \t]*$$/ { fn = 1; next } \
	  fn == 1 && c ~ /(HAL_ADCEx_Calibration_Start|HAL_ADC_Init|HAL_ADC_DeInit)\(/ { print "FAIL [FW.70]: калібрування чи ініт АЦП усередині читання — їх несе лише дужка, рядок " NR ": " $$0; bad = 1 } \
	  fn == 1 { if ($$0 ~ /^}/) fn = 0; next } \
	  /^static int Pot_Hal_Sum\(.*\)[ \t]*$$/ { ps = 1; next } \
	  ps == 1 && /^}/ { ps = 0 } \
	  c ~ /Logger_Adc_Sum\(/ { if (ps != 1) { print "FAIL [FW.70]: Logger_Adc_Sum поза Pot_Hal_Sum — вибірка датчика йде лише через PotDendro_Sense у дужці, рядок " NR ": " $$0; bad = 1 } nas++ } \
	  c ~ /Pot_Hal_Sum\(/ { print "FAIL [FW.70]: Pot_Hal_Sum викликано напряму, повз PotDendro_Sense, рядок " NR ": " $$0; bad = 1 } \
	  c ~ /PotDendro_Sense\(/ { ns++ } \
	  /^static void Logger_Measure\(.*\)[ \t]*$$/ { lm = 1; ls = 0; nm++; next } \
	  /^static void Logger_Boot\(.*\)[ \t]*$$/ { lb = 1; l1 = 0; nl++; next } \
	  (lm == 1 || lb == 1) && c ~ /(&hadc|hadc[.]|Soldier_Adc_Read\(|MX_ADC_Init\()/ { print "FAIL [FW.70]: АЦП напряму в Logger_Measure чи Logger_Boot — у логера він живе лише в дужці довкола PotDendro_Sense, рядок " NR ": " $$0; bad = 1 } \
	  lm == 1 { if ($$0 ~ /^}/) { if (ls != 3) { print "FAIL [FW.70]: Logger_Measure — не рівно Soldier_Adc_Power_Up → PotDendro_Sense → Soldier_Adc_Power_Down (дійшло до кроку " ls + 0 "), рядок " NR; bad = 1 } lm = 2; next } \
	            if (c ~ /^[ \t]*[{]?[ \t]*$$/) next; \
	            if (ls < 3 && c ~ L[ls]) { ls++; next } \
	            if (ls == 1 || ls == 2 || c ~ /(Soldier_Adc_Power_|PotDendro_Sense)/) { print "FAIL [FW.70]: зайвий чи не в порядку оператор у дужці Logger_Measure, рядок " NR ": " $$0; bad = 1 } \
	            if (!ls && (c ~ B || c ~ /^[ \t]*#/)) { print "FAIL [FW.70]: розгалуження перед дужкою Logger_Measure — вимір безумовний, рядок " NR ": " $$0; bad = 1 } next } \
	  lb == 1 { if ($$0 ~ /^}/) { lb = 2; next } \
	            if (c ~ /^[ \t]*[{]?[ \t]*$$/) next; \
	            if (!l1) { l1 = 1; if (c !~ L[2]) { print "FAIL [FW.70]: перший оператор Logger_Boot — не Soldier_Adc_Power_Down(): аналог від MX_ADC_Init пережив би вікно й перший сон циклу логера, рядок " NR ": " $$0; bad = 1 } } \
	            else if (c ~ /Soldier_Adc_Power_/) { print "FAIL [FW.70]: дужка АЦП у Logger_Boot — вона живе в Logger_Measure, рядок " NR ": " $$0; bad = 1 } next } \
	  bu == 1 { if ($$0 ~ /^}/) { if (su != 4) { print "FAIL [FW.54]: тіло Soldier_Adc_Power_Up — не рівно HAL_ADC_Init → калібрування → шляхи TSEN+VREFEN → пауза (дійшло до кроку " su + 0 "), рядок " NR; bad = 1 } bu = 2; next } \
	            if (c ~ /^[ \t]*[{]?[ \t]*$$/) next; \
	            if (su < 4 && c ~ U[su]) su++; else { print "FAIL [FW.54]: зайвий чи не в порядку оператор у тілі Soldier_Adc_Power_Up, рядок " NR ": " $$0; bad = 1 } next } \
	  bd == 1 { if ($$0 ~ /^}/) { if (!d1) { print "FAIL [FW.54]: тіло Soldier_Adc_Power_Down без (void)HAL_ADC_DeInit(&hadc), рядок " NR; bad = 1 } bd = 2; next } \
	            if (c ~ /^[ \t]*[{]?[ \t]*$$/) next; \
	            if (!d1 && c ~ D0) d1 = 1; else { print "FAIL [FW.54]: зайвий оператор у тілі Soldier_Adc_Power_Down (воно — лише HAL_ADC_DeInit), рядок " NR ": " $$0; bad = 1 } next } \
	  c ~ /(&hadc|hadc[.])/ { print "FAIL [FW.54]: hadc поза дозволеними тілами (Soldier_Adc_Read · Logger_Adc_Sum · Power_Up/Down) — поза дужкою АЦП без такту, і засувка помилки отруїть наступний цикл, рядок " NR ": " $$0; bad = 1 } \
	  c ~ /^[ \t]*MX_ADC_Init\(\);/ { a = 1; ni++; if (nb) { print "FAIL [FW.70]: MX_ADC_Init() після Logger_Boot — аналог, що його Logger_Boot погасив, знову живий, рядок " NR; bad = 1 } } \
	  lbd && dep < lbd { a = as; lbd = 0 } \
	  c ~ /^[ \t]*Logger_Boot\(/ { nb++; if (pc !~ /^[ \t]*#[ \t]*if FW70_LOGGER_ENABLED[ \t]*$$/) { print "FAIL [FW.70]: Logger_Boot — не перший безумовний оператор під #if FW70_LOGGER_ENABLED, рядок " NR; bad = 1 } as = a; a = 0; lbd = dep } \
	  c !~ /^[ \t]*$$/ { pc = c } \
	  c ~ /^[ \t]*Soldier_Adc_Power_Up\(\);/ { if (dep) { print "FAIL [FW.54]: Soldier_Adc_Power_Up() під препроцесором, рядок " NR; bad = 1 } a = 1; br = 1; na++; next } \
	  c ~ /^[ \t]*Soldier_Adc_Power_Down\(\);/ { if (dep) { print "FAIL [FW.54]: Soldier_Adc_Power_Down() під препроцесором — у збірці без гейта аналог не гасне, рядок " NR; bad = 1 } a = 0; br = 0; next } \
	  br && (c ~ /^[ \t]*#/ || c ~ B) { print "FAIL [FW.54]: розгалуження в дужці аналогу АЦП — вона пряма лінія, рядок " NR ": " $$0; bad = 1 } \
	  c ~ /Soldier_Adc_Read\(/ && !br { print "FAIL [FW.54]: читання АЦП поза дужкою Soldier_Adc_Power_Up/Down, рядок " NR ": " $$0; bad = 1 } \
	  a && (c ~ S || c ~ /goto[ \t]+phase5_kenosis/ || c ~ /^[ \t]*phase5_kenosis:/) { print "FAIL [FW.54]: вхід у сон із живим аналогом АЦП — бракує Soldier_Adc_Power_Down(), рядок " NR ": " $$0; bad = 1 } \
	  END { if (nu != 1 || nd != 1) { print "FAIL [FW.54]: дефініцій Soldier_Adc_Power_Up/Down " nu + 0 "/" nd + 0 " — має бути рівно по одній"; bad = 1 } \
	        if (!na) { print "FAIL [FW.54]: у циклі немає дужки Soldier_Adc_Power_Up()"; bad = 1 } \
	        if (nm != 1 || nl != 1 || ns != 1) { print "FAIL [FW.70]: Logger_Measure · Logger_Boot · викликів PotDendro_Sense — " nm + 0 " · " nl + 0 " · " ns + 0 ", має бути рівно по одному"; bad = 1 } \
	        if (nas != 1 || nb != 1 || ni != 1) { print "FAIL [FW.70]: викликів Logger_Adc_Sum · Logger_Boot · MX_ADC_Init — " nas + 0 " · " nb + 0 " · " ni + 0 ", має бути рівно по одному"; bad = 1 } \
	        exit bad }' ../soldier/main.c
	@awk 'BEGIN { B = "(^|[^A-Za-z0-9_])(if|for|while|switch|goto|return|break|continue)([^A-Za-z0-9_]|$$)"; \
	              R[0] = "^[ \t]*__HAL_RTC_WRITEPROTECTION_DISABLE[(]&hrtc[)];[ \t]*$$"; \
	              R[1] = "^[ \t]*[(]void[)]HAL_RTC_WaitForSynchro[(]&hrtc[)];[ \t]*$$"; \
	              R[2] = "^[ \t]*__HAL_RTC_WRITEPROTECTION_ENABLE[(]&hrtc[)];[ \t]*$$" } \
	  { c = $$0; gsub("/[*][^*]*[*]+([^/*][^*]*[*]+)*/", "", c); sub("//.*", "", c) } \
	  /^static void (Logger_Cycle_Sleep\(void \*io\)|Soldier_Stop2_Enter\(void\))[ \t]*$$/ { lcs = 1; next } \
	  lcs == 1 { if ($$0 ~ /^}/) lcs = 0; next } \
	  /^static void Silken_Rtc_Resync\(void\)[ \t]*$$/ { rb = 1; rs = 0; nr++; next } \
	  rb == 1 { if ($$0 ~ /^}/) { if (rs != 3) { print "FAIL [FW.49]: тіло Silken_Rtc_Resync — не рівно WRITEPROTECTION_DISABLE → HAL_RTC_WaitForSynchro → WRITEPROTECTION_ENABLE, рядок " NR; bad = 1 } rb = 2; next } \
	            if (c ~ /^[ \t]*[{]?[ \t]*$$/) next; \
	            if (rs < 3 && c ~ R[rs]) rs++; else { print "FAIL [FW.49]: зайвий оператор у тілі Silken_Rtc_Resync, рядок " NR ": " $$0; bad = 1 } next } \
	  bootrtc == 1 && c !~ /^[ \t]*(MX_[A-Z0-9]+(_UART)?_Init\(\);[ \t]*)?$$/ { if (c !~ /^[ \t]*Silken_Rtc_Resync\(\);/) { print "FAIL [FW.49]: перше за MX_*_Init() після MX_RTC_Init() — не Silken_Rtc_Resync(): після скиду тіньові регістри календаря скинуті, рядок " NR; bad = 1 } bootrtc = 2 } \
	  c ~ /^[ \t]*MX_RTC_Init\(\);/ { bootrtc = 1; nb++ } \
	  /^void HAL_PWR_PVDCallback/ { p = 1; p1 = ""; p2 = "" } \
	  p == 1 && c ~ /^[ \t]*Radio\.Standby\(\);/ { if (p1 !~ /^[ \t]*MX_SUBGHZ_Init\(\);[ \t]*$$/ || p2 ~ /^[ \t]*#[ \t]*(if|ifdef|ifndef|else|elif)/ || p2 ~ B) { print "FAIL [FW.54]: у PVD-колбеку рядок перед Radio.Standby() — не безумовний MX_SUBGHZ_Init() (PVD будить і зі STOP2), рядок " NR; bad = 1 } else pv = 1; p = 2 } \
	  p == 1 && c !~ /^[ \t]*$$/ { p2 = p1; p1 = c } \
	  c ~ /HAL_PWREx_EnterSTOP2Mode[ \t]*\(/ { print "FAIL [FW.54]: вхід у STOP2 повз Soldier_Stop2_Enter, рядок " NR; bad = 1 } \
	  c ~ /^[ \t]*Soldier_Stop2_Enter\(\);[ \t]*$$/ { w = 1; dep = 0; r0 = 1; n++; next } \
	  w == 1 && c ~ /^[ \t]*#[ \t]*if/ { if (dep || c !~ /^[ \t]*#if BME280_GLUE_ENABLED[ \t]*$$/) { print "FAIL [FW.54]: препроцесор у вікні пробудження (дозволено лише #if BME280_GLUE_ENABLED), рядок " NR; bad = 1 } dep++; next } \
	  w == 1 && c ~ /^[ \t]*#[ \t]*(else|elif)/ { print "FAIL [FW.54]: #else/#elif у вікні пробудження, рядок " NR; bad = 1; next } \
	  w == 1 && c ~ /^[ \t]*#[ \t]*endif/ { if (dep) dep--; else w = 2; next } \
	  w == 1 && c ~ B { print "FAIL [FW.54]: розгалуження у вікні пробудження — відновлення безумовне, рядок " NR ": " $$0; bad = 1 } \
	  w == 1 && !r3 && c ~ /(Radio\.|Lora_Phy_)[A-Za-z_]+\(/ { print "FAIL [FW.54]: радіо до MX_SUBGHZ_Init() після пробудження, рядок " NR; bad = 1 } \
	  w == 1 { if (dep == 0 && c ~ /^[ \t]*HAL_RNG_Init\(&hrng\);/) r1 = 1; \
	           if (dep == 0 && c ~ /^[ \t]*__HAL_RCC_AES_CLK_ENABLE\(\);/) ra = 1; \
	           if (dep == 0 && c ~ /^[ \t]*HAL_CRYP_Init\(&hcryp\);/) { if (!ra) { print "FAIL [FW.54]: HAL_CRYP_Init до __HAL_RCC_AES_CLK_ENABLE — з READY MspInit не біжить, AES без такту, рядок " NR; bad = 1 } r2 = 1 } \
	           if (dep == 0 && c ~ /^[ \t]*MX_SUBGHZ_Init\(\);/) r3 = 1; \
	           if (dep == 1 && c ~ /^[ \t]*MX_I2C_Sense_Init\(\);/) r4 = 1 } \
	  END { if (n != 1 || !(r0 && r1 && ra && r2 && r3 && r4)) { print "FAIL [FW.54]: після пробудження зі STOP2 не відновлено те, що Stop 2 скидає чи застигає — RTC · RNG · AES-такт · CRYP · SUBGHZ · шина BME280 = " r0 + 0 r1 + 0 ra + 0 r2 + 0 r3 + 0 r4 + 0 " (входів у STOP2: " n + 0 ")"; bad = 1 } \
	        if (nr != 1 || nb != 1 || bootrtc != 2) { print "FAIL [FW.49]: Silken_Rtc_Resync — дефініцій " nr + 0 ", MX_RTC_Init — " nb + 0 "; ресинхронізація після старту не перевірена"; bad = 1 } \
	        if (p == 0 || !pv) { print "FAIL [FW.54]: PVD-колбек без MX_SUBGHZ_Init()"; bad = 1 } \
	        exit bad }' ../soldier/main.c
	@awk '{ sub(/\/\/.*/, "") } \
	  /HAL_PWR_EnterSTANDBYMode\(/ { n_enter++; if ($$0 !~ /^static void Standby_Enter_Hw\(void\)/) { print "FAIL [FW.66 S5]: вхід у Standby повз Silken_Standby_Enter, рядок " NR; bad = 1 } } \
	  /RTC_BKP_DR7/ && /HAL_RTCEx_BKUPWrite\(/ { n_w++ } \
	  /^static void Standby_Write_Wake_Marker\(void\)[ \t]*\{[ \t]*HAL_RTCEx_BKUPWrite\(&hrtc, RTC_BKP_DR7, SILKEN_STANDBY_WAKE_MAGIC\);[ \t]*\}/ { n_mark++ } \
	  /HAL_RTCEx_BKUPWrite\(&hrtc, RTC_BKP_DR7, 0u\);/ { n_clr++; clr_at = NR } \
	  /Silken_Wake_From_Standby\(/ { wake_at = NR } \
	  /HAL_RTCEx_BKUPRead\(&hrtc, RTC_BKP_DR7\)/ { n_r++; if (NR - wake_at > 1) { print "FAIL [FW.66 S5]: DR7 читає не рішення пробудження, рядок " NR; bad = 1 } rd_at = NR } \
	  /\.write_wake_marker[ \t]*=[ \t]*Standby_Write_Wake_Marker,/ { n_op++ } \
	  END { if (n_enter != 1) { print "FAIL [FW.66 S5]: HAL_PWR_EnterSTANDBYMode — очікувано рівно один (у Standby_Enter_Hw), знайдено " n_enter + 0; bad = 1 } \
	        if (n_mark != 1) { print "FAIL [FW.66 S5]: маркер пробудження пишеться не безумовним тілом Standby_Write_Wake_Marker"; bad = 1 } \
	        if (n_clr != 1 || clr_at <= rd_at) { print "FAIL [FW.66 S5]: маркер не гаситься одразу після читання (одноразовий)"; bad = 1 } \
	        if (n_w != 2) { print "FAIL [FW.66 S5]: записів DR7 очікувано 2 (маркер + гасіння), знайдено " n_w + 0; bad = 1 } \
	        if (n_r != 1) { print "FAIL [FW.66 S5]: читань DR7 очікувано 1, знайдено " n_r + 0; bad = 1 } \
	        if (n_op != 1) { print "FAIL [FW.66 S5]: маркер не стоїть іменованим полем g_standby_ops"; bad = 1 } \
	        exit bad }' ../soldier/main.c
# [FW.70 · SEC.15] Руки власного циклу логера (гейт FW70_LOGGER_CYCLE_ENABLED), яких host не компілює:
# тіла — рівно ці оператори в цьому порядку (E[тіло, крок]), однорядкові руки й таблиця ops — дослівно (Q);
# дефолт гейта — 0; WUTR і WUTE чіпає одна функція; цикл стоїть одразу за Logger_Boot і до ключів.
# Стеля: текст, не кремній — пробудження судить стенд. ⚠️ У рядках awk — голий «#», не «\#»: mawk (Ubuntu)
# лишає зворотну риску, macOS awk знімає, і пін був би червоним лише в CI.
	@awk 'BEGIN { \
	    E["sleep",0] = "(void)io;"; E["sleep",1] = "Soldier_Stop2_Enter();"; N["sleep"] = 2; \
	    E["enter",0] = "Soldier_Stop2_Prepare();"; E["enter",1] = "HAL_PWREx_EnterSTOP2Mode(PWR_STOPENTRY_WFI);"; \
	    E["enter",2] = "HAL_ResumeTick();"; E["enter",3] = "Silken_Rtc_Resync();"; N["enter"] = 4; \
	    E["prep",0] = "#if BME280_GLUE_ENABLED"; E["prep",1] = "if (hi2c_sense.Instance != NULL) __HAL_I2C_DISABLE(&hi2c_sense);"; E["prep",2] = "#endif"; \
	    E["prep",3] = "for (uint32_t n = 0u; n < SOLDIER_LDORDY_POLLS && READ_BIT(PWR->SR2, PWR_SR2_LDORDY) == 0u; n++) { }"; \
	    E["prep",4] = "HAL_SuspendTick();"; N["prep"] = 5; \
	    E["meas",0] = "(void)io;"; E["meas",1] = "PotDendroReading pr;"; E["meas",2] = "Soldier_Adc_Power_Up();"; \
	    E["meas",3] = "PotDendro_Sense(&logger_pot_ops, NULL, &pr);"; E["meas",4] = "Soldier_Adc_Power_Down();"; \
	    E["meas",5] = "Bme280_Reading br;"; E["meas",6] = "MX_I2C_Sense_Init();"; \
	    E["meas",7] = "Bme280_Sense(&g_bme280_ops, &hi2c_sense, Bme280_Hal_Power, &br);"; \
	    E["meas",8] = "__HAL_I2C_DISABLE(&hi2c_sense);"; E["meas",9] = "LogM_From_Sensors(m, &pr, &br);"; N["meas"] = 10; \
	    E["arm",0] = "uint32_t counter;"; E["arm",1] = "if (!Silken_Wut_Counter(period_s, &counter)) return 0u;"; \
	    E["arm",2] = "HAL_PWR_EnableBkUpAccess();"; E["arm",3] = "HAL_NVIC_SetPriority(RTC_WKUP_IRQn, 1, 0);"; E["arm",4] = "HAL_NVIC_EnableIRQ(RTC_WKUP_IRQn);"; \
	    E["arm",5] = "return (HAL_RTCEx_SetWakeUpTimer_IT(&hrtc, counter, RTC_WAKEUPCLOCK_CK_SPRE_16BITS, 0u) == HAL_OK) ? 1u : 0u;"; N["arm"] = 6; \
	    E["run",0] = "HAL_RNG_DeInit(&hrng);"; E["run",1] = "LogRun run;"; E["run",2] = "LogRun_Init(&run);"; \
	    E["run",3] = "for (;;) LogRun_Tick(&run, &logger_journal, &logger_run_ops, NULL);"; N["run"] = 4; \
	    Q[1] = "void RTC_WKUP_IRQHandler(void) { HAL_RTCEx_WakeUpTimerIRQHandler(&hrtc); }"; \
	    Q[2] = "static void Logger_Cycle_Dog(void *io) { (void)io; HAL_IWDG_Refresh(&hiwdg); }"; \
	    Q[3] = "static uint8_t Logger_Cycle_Arm(void *io, uint32_t period_s) { (void)io; return Soldier_Wut_Arm(period_s); }"; \
	    Q[4] = "static void Logger_Cycle_Wait(void *io, uint32_t s) { (void)io; HAL_Delay(s * 1000u); }"; \
	    Q[5] = ".dog = Logger_Cycle_Dog, .now = Logger_Con_Now, .measure = Logger_Measure,"; \
	    Q[6] = ".arm = Logger_Cycle_Arm, .sleep = Logger_Cycle_Sleep, .wait = Logger_Cycle_Wait };"; \
	    Q[7] = "static void Standby_Enter_Hw(void) { HAL_SuspendTick(); HAL_PWR_EnterSTANDBYMode(); HAL_ResumeTick(); }"; \
	    Q[8] = "static const Bme280_Ops g_bme280_ops = { Bme280_Hal_Read, Bme280_Hal_Write, Bme280_Hal_Delay, Bme280_Hal_Recover };"; \
	    Q[9] = "static void Bme280_Hal_Recover(void *io) { (void)io; g_bme280_bus_errors++; HAL_Delay(1u); MX_I2C_Sense_Init(); }"; \
	    Q[10] = "#define SOLDIER_LDORDY_POLLS 1000u"; nq = 10 } \
	  { c = $$0; gsub("/[*][^*]*[*]+([^/*][^*]*[*]+)*/", "", c); sub("//.*", "", c); gsub(/[ \t]+/, " ", c); gsub(/^ | $$/, "", c) } \
	  c == "" { next } \
	  c ~ /WakeUpTimer(_IT)?\(|WAKEUPTIMER_(ENABLE|DISABLE)|RTC->WUTR|RTC_CR_WUTE/ && c != Q[1] { nw++ } \
	  { for (q = 1; q <= nq; q++) if (c == Q[q]) got[q]++ } \
	  c ~ /^#define[ \t]+FW70_LOGGER_CYCLE_ENABLED[ \t]/ { nd++; if (c !~ /[ \t]0$$/) { print "FAIL [FW.70]: дефолт FW70_LOGGER_CYCLE_ENABLED — не 0: пробудження на стенді ще не доведено, рядок " NR; bad = 1 } } \
	  c == "static void Logger_Cycle_Sleep(void *io)" { b = "sleep"; k = 0; seen[b]++; next } \
	  c == "static void Soldier_Stop2_Enter(void)" { b = "enter"; k = 0; seen[b]++; next } \
	  c == "static void Soldier_Stop2_Prepare(void)" { b = "prep"; k = 0; seen[b]++; next } \
	  c == "static void Logger_Measure(void *io, LogCMeas *m)" { b = "meas"; k = 0; seen[b]++; next } \
	  c == "void HAL_PWR_PVDCallback(void)" { cb = 1; asleep = 0 } \
	  cb && $$0 ~ /^}/ { cb = 0 } \
	  cb && c == "Radio.Sleep();" { asleep = 1 } \
	  cb && asleep && c == "Soldier_Stop2_Prepare();" && p1 !~ /^(if|else|for|while|#)/ { npvd++ } \
	  c == "Soldier_Stop2_Enter();" && b == "" { nph++; if (p1 != "#else") { print "FAIL [FW.54]: вхід у сон Фази 5 — не безумовний у гілці #else гейта Standby, рядок " NR; bad = 1 } } \
	  c == "Soldier_Stop2_Prepare();" { npr++ } \
	  c == "static uint8_t Soldier_Wut_Arm(uint32_t period_s)" { b = "arm"; k = 0; seen[b]++; next } \
	  c == "__attribute__((noreturn)) static void Logger_Run(void)" { b = "run"; k = 0; seen[b]++; next } \
	  b != "" && c == "{" { next } \
	  b != "" && c == "}" { if (k != N[b]) { print "FAIL [FW.70]: тіло «" b "» циклу логера обірвано на кроці " k ", рядок " NR; bad = 1 } b = ""; next } \
	  b != "" { if (c != E[b,k]) { print "FAIL [FW.70]: тіло «" b "» циклу логера, крок " k ": очікувано «" E[b,k] "», рядок " NR ": " c; bad = 1 } k++; next } \
	  p2 ~ /^Logger_Boot\(/ && p1 == "#if FW70_LOGGER_CYCLE_ENABLED" && c == "Logger_Run();" { nrun++; if (keys) { print "FAIL [FW.70]: Logger_Run() після Load_AES_Key — плата без ключів до циклу не дійде, рядок " NR; bad = 1 } } \
	  c == "Load_AES_Key();" { keys = 1 } \
	  { p2 = p1; p1 = c } \
	  END { if (nw != 1) { print "FAIL [SEC.15]: писачів таймера пробудження — " nw + 0 ", має бути один (Soldier_Wut_Arm)"; bad = 1 } \
	        if (nd != 1) { print "FAIL [FW.70]: дефолтів гейта FW70_LOGGER_CYCLE_ENABLED — " nd + 0 ", має бути один"; bad = 1 } \
	        for (q = 1; q <= nq; q++) if (got[q] != 1) { print "FAIL [FW.70]: рука циклу логера — рядків «" Q[q] "» " got[q] + 0 ", має бути рівно один"; bad = 1 } \
	        if (seen["sleep"] != 1 || seen["enter"] != 1 || seen["prep"] != 1 || seen["arm"] != 1 || seen["run"] != 1) { print "FAIL [FW.70]: тіл сну · входу в Stop 2 · підготовки · армінгу · Logger_Run — " seen["sleep"] + 0 " · " seen["enter"] + 0 " · " seen["prep"] + 0 " · " seen["arm"] + 0 " · " seen["run"] + 0 ", має бути по одному"; bad = 1 } \
	        if (npr != 2) { print "FAIL [FW.54]: Soldier_Stop2_Prepare — викликів " npr + 0 ", має бути два (Soldier_Stop2_Enter і кома PVD)"; bad = 1 } \
	        if (npvd != 1 || nph != 1 || seen["meas"] != 1) { print "FAIL [FW.54]: підготовка сну в комі PVD після Radio.Sleep() · вхід Фази 5 · тіло Logger_Measure — " npvd + 0 " · " nph + 0 " · " seen["meas"] + 0 ", має бути по одному"; bad = 1 } \
	        if (nrun != 1) { print "FAIL [FW.70]: Logger_Run() не стоїть одразу за Logger_Boot під гейтом циклу"; bad = 1 } \
	        exit bad }' ../soldier/main.c
# [гоча firmware #30] Чужий прапорець FLASH->SR валить НАСТУПНУ операцію: одразу за кожним Unlock — гасіння. А пише у Flash
# лише Silken_Flash_Program_Dw (flash_eccd.h): він один скидає кеш даних, без чого перечитування записаного сліпе.
	@awk '{ c = $$0; sub("//.*", "", c); gsub(/[ \t]+/, "", c) } c == "" { next } \
	  u && c != "__HAL_FLASH_CLEAR_FLAG(FLASH_FLAG_SR_ERRORS);" { print "FAIL [FW.70]: після HAL_FLASH_Unlock() немає гасіння FLASH_FLAG_SR_ERRORS, " FILENAME ":" FNR; bad = 1 } \
	  { u = (c == "HAL_FLASH_Unlock();"); n += u } \
	  c ~ /HAL_FLASH_Program\(/ && FILENAME !~ /flash_eccd/ { print "FAIL [FW.70]: запис у Flash повз Silken_Flash_Program_Dw, " FILENAME ":" FNR; bad = 1 } \
	  c ~ /HAL_FLASH_Program\(/ { w++ } \
	  END { if (n != 5 || w != 1) { print "FAIL [FW.70]: HAL_FLASH_Unlock — " n + 0 " (чотири стирання й один запис), HAL_FLASH_Program — " w + 0 " (один): пін осліп"; bad = 1 } exit bad }' ../soldier/main.c ../queen/main.c ../common/flash_eccd.h

$(BINDIR)/test_queen: test_queen_logic.c ../common/silken_crc.h ../common/flash_keys.h ../queen/cmd_token.h ../queen/cmd_dedup.h ../queen/queen_uid.h ../queen/queen_time.h ../common/ota_seal_wire.h \
                     ../queen/ota_window.h ../queen/rx_route.h ../common/ttl_byte.h ../common/wall_time.h \
                     ../queen/cifo_cache.h ../common/queen_attest.h ../queen/coap_pdu.h ../queen/lora_rx_ring.h ../common/lora_ccm.h \
                     ../queen/sim7070_init.h ../queen/sim7070_coap.h ../queen/at_engine.h \
                     ../queen/ota_rerequest_table.h ../common/ota_rerequest_wire.h
	$(CC) $(CFLAGS) -o $@ test_queen_logic.c

$(BINDIR)/test_soldier: test_soldier_logic.c ../common/flash_keys.h ../common/ema_filter.h ../common/soldier_dr0.h ../common/contract_guard.h ../common/reset_cause.h ../common/standby_wake.h ../common/lorenz_seed.h ../common/silken_sha256.h ../common/silken_crc.h ../common/adc_convert.h ../common/wall_time.h ../common/beacon_dedup.h ../common/tx_defer.h ../common/acoustic_ledger.h ../common/ota_seal.h ../common/ota_seal_wire.h ../common/ota_rerequest_wire.h \
                       ../soldier/ota_assembly.h ../soldier/did_derive.h ../common/ota_antirollback.h ../common/flash_kv.h ../common/flash_kv.c $(MONOCYPHER_C)
	$(CC) $(CFLAGS) $(MONOCYPHER_INC) -o $@ test_soldier_logic.c ../common/flash_kv.c $(MONOCYPHER_C)

# [FW.23] Ed25519-печатка OTA — паритет поза Monocypher: золотий вектор Ruby-пакувальника,
# OpenSSL як незалежний підписувач/перевіряльник, стрімінг ≡ crypto_ed25519_check.
$(BINDIR)/test_ota_seal: test_ota_seal.c ../common/ota_seal.h ../common/flash_keys.h ../common/ota_seal_wire.h $(MONOCYPHER_C)
	$(CC) $(CFLAGS) $(OPENSSL_CFLAGS) $(MONOCYPHER_INC) -o $@ test_ota_seal.c $(MONOCYPHER_C) $(OPENSSL_LIBS)

$(BINDIR)/test_tdma_schedule: test_tdma_schedule.c ../common/tdma_schedule.h
	$(CC) $(CFLAGS) -o $@ test_tdma_schedule.c

# [ARCH.26 L3] CAD-нюх Провідника + PANIC extended-preamble — pure, без HAL.
$(BINDIR)/test_cad_sniff: test_cad_sniff.c ../common/cad_sniff.h ../common/wall_time.h ../common/lora_phy.h
	$(CC) $(CFLAGS) -o $@ test_cad_sniff.c

# [FW.61] Єдиний host-тест, що лінкується проти ВЕНДОРСЬКОГО radio.h: він
# визначає `const struct Radio_s Radio` заглушками-записувачами й ганяє той
# самий шов, що прошивки. Тому окремий -I на radio_driver — решта сюїти
# драйвера не бачить і бачити не повинна.
$(BINDIR)/test_lora_phy: test_lora_phy.c ../common/lora_phy.h ../common/lora_phy_apply.h
	$(CC) $(CFLAGS) -I../extern/subghz-phy/radio_driver -o $@ test_lora_phy.c

$(BINDIR)/test_tx_duty: test_tx_duty.c ../queen/tx_duty.h ../common/ota_rerequest_wire.h ../common/ota_seal_wire.h
	$(CC) $(CFLAGS) -o $@ test_tx_duty.c

$(BINDIR)/test_standby_wake: test_standby_wake.c ../common/standby_wake.h
	$(CC) $(CFLAGS) -o $@ test_standby_wake.c

$(BINDIR)/test_bio_contract: test_bio_contract.c
	$(CC) $(CFLAGS) -o $@ test_bio_contract.c -lm

# [FW.25] Compute_LogMel parity vs silken_ml golden vectors (docs/03_03 §3.4).
# Generated tables come from `python -m silken_ml.codegen.emit_c` (committed).
$(BINDIR)/test_logmel: test_logmel.c ../common/logmel.c ../common/logmel.h \
                       ../common/logmel_contract.h ../common/logmel_hann_table.h \
                       ../common/logmel_mel_bank.h ../common/logmel_golden_vectors.h
	$(CC) $(CFLAGS) -I../common -o $@ test_logmel.c ../common/logmel.c -lm

$(BINDIR)/test_encryption: test_encryption.c ../queen/coap_iv.h ../common/silken_sha256.h
	$(CC) $(CFLAGS) $(OPENSSL_CFLAGS) -o $@ test_encryption.c $(OPENSSL_LIBS)

# [FW.3/FW.56/FW.60] AT-токенайзер + CoAP PDU + розмови з SIM7070G — pure, без OpenSSL.
$(BINDIR)/test_at_engine: test_at_engine.c ../queen/at_engine.h ../queen/coap_pdu.h ../queen/sim7070_coap.h ../queen/sim7070_udp.h \
                          ../queen/cifo_cache.h ../queen/rx_route.h ../common/ota_rerequest_wire.h ../common/ota_seal_wire.h ../common/lora_ccm.h ../common/queen_attest.h
	$(CC) $(CFLAGS) -o $@ test_at_engine.c

# [FW.3] Кільце-вид поверх circular-DMA RX — гонки знімка/IRQ, overrun, wrap.
$(BINDIR)/test_uart_rx_ring: test_uart_rx_ring.c ../queen/uart_rx_ring.h ../queen/at_engine.h
	$(CC) $(CFLAGS) -o $@ test_uart_rx_ring.c

# [ARCH.28/FW.54] Flash-KV журнал — RAM-мок + power-cut fault-injection.
# (+ FW.2 FC high-water — споживацька секція поверх KV.)
$(BINDIR)/test_flash_kv: test_flash_kv.c ../common/flash_kv.c ../common/flash_kv.h ../common/silken_crc.h ../common/fc_hiwater.h ../common/lora_ccm.h ../common/beacon_dedup.h ../common/wall_time.h ../common/flash_keys.h ../common/ota_antirollback.h
	$(CC) $(CFLAGS) -I../common -o $@ test_flash_kv.c ../common/flash_kv.c

# [ARCH.28] та сама ціль: модель сторінки — кожна біда на кожній операції.
$(BINDIR)/test_flash_kv_model: test_flash_kv_model.c ../common/flash_kv.c ../common/flash_kv.h ../common/silken_crc.h
	$(CC) $(CFLAGS) -I../common -o $@ test_flash_kv_model.c ../common/flash_kv.c

# [ARCH.35] W25Q32 sector-ring — NOR-мок (program 1→0) + power-cut fault-injection.
$(BINDIR)/test_flash_ring: test_flash_ring.c ../common/flash_ring.c ../common/flash_ring.h
	$(CC) $(CFLAGS) -I../common -o $@ test_flash_ring.c ../common/flash_ring.c

$(BINDIR)/test_cifo_ring: test_cifo_ring.c ../common/flash_ring.c ../common/flash_ring.h ../queen/cifo_ring.h ../queen/cifo_cache.h ../queen/rx_route.h ../common/lora_ccm.h ../common/queen_attest.h ../queen/coap_pdu.h
	$(CC) $(CFLAGS) -I../common -o $@ test_cifo_ring.c ../common/flash_ring.c

# [HW.32] BME280 компенсація (int datasheet §8.2 ↔ float-референс §8.1) + VPD-confounder.
$(BINDIR)/test_bme280: test_bme280.c ../common/bme280.h ../common/lora_ccm.h
	$(CC) $(CFLAGS) -I../common -o $@ test_bme280.c -lm

# [HW.16] DS18B20 scratchpad → °C×100 — CRC-8/MAXIM, таблиця даташита, пастка power-on +85 °C.
$(BINDIR)/test_ds18b20: test_ds18b20.c ../common/ds18b20.h
	$(CC) $(CFLAGS) -I../common -o $@ test_ds18b20.c

# [FW.52-г] OTA contract blob writer — RAM-мок + magic-LAST power-cut safety.
$(BINDIR)/test_logger_journal: test_logger_journal.c ../common/logger_journal.h ../common/logger_console.h ../common/logger_cycle.h ../common/logger_measure.h ../common/logger_run.h ../common/rtc_source.h ../common/wut.h ../common/pot_dendro.h ../common/bme280.h ../common/wall_time.h
	$(CC) $(CFLAGS) -o $@ test_logger_journal.c -lm

$(BINDIR)/test_rtc_source: test_rtc_source.c ../common/rtc_source.h
	$(CC) $(CFLAGS) -o $@ test_rtc_source.c

$(BINDIR)/test_pot_dendro: test_pot_dendro.c ../common/pot_dendro.h ../common/logger_journal.h
	$(CC) $(CFLAGS) -o $@ test_pot_dendro.c

$(BINDIR)/test_torn_bench: test_torn_bench.c ../common/torn_bench.h ../common/logger_journal.h ../common/reset_cause.h ../common/flash_kv.c ../common/flash_kv.h ../common/silken_crc.h
	$(CC) $(CFLAGS) -I../common -o $@ test_torn_bench.c ../common/flash_kv.c

$(BINDIR)/test_flash_ota: test_flash_ota.c ../common/flash_ota.c ../common/flash_ota.h ../common/flash_kv.h
	$(CC) $(CFLAGS) -I../common -o $@ test_flash_ota.c ../common/flash_ota.c

$(BINDIR)/test_pull_mac: test_pull_mac.c ../queen/pull_mac.h ../common/silken_sha256.h
	$(CC) $(CFLAGS) -o $@ test_pull_mac.c

# [L1 QATT] Queen-attestation конверт — Monocypher (pinned submodule) ↔ OpenSSL
# parity + end-to-end збірка/розбір; golden-KAT дзеркалиться у RSpec.
$(BINDIR)/test_queen_attest: test_queen_attest.c ../common/queen_attest.h \
                             ../common/reset_cause.h \
                             $(MONOCYPHER_SRC)/monocypher.c \
                             $(MONOCYPHER_SRC)/optional/monocypher-ed25519.c
	$(CC) $(CFLAGS) $(OPENSSL_CFLAGS) -I$(MONOCYPHER_SRC) -I$(MONOCYPHER_SRC)/optional \
	  -o $@ test_queen_attest.c \
	  $(MONOCYPHER_SRC)/monocypher.c $(MONOCYPHER_SRC)/optional/monocypher-ed25519.c \
	  $(OPENSSL_LIBS)

# [FW.17] Hash-Ratchet ротація LoRa-ключа — pure-C KAT (parity з RSpec).
$(BINDIR)/test_key_ratchet: test_key_ratchet.c ../common/key_ratchet.h ../common/silken_sha256.h ../common/downlink_ccm.h ../common/lora_ccm.h ../common/ccm_kat_vectors.h
	$(CC) $(CFLAGS) -o $@ test_key_ratchet.c

# [FW.20-Q2] Черга Soldier-bound команд (0x9E) — рефлекс-реле Королеви.
$(BINDIR)/test_soldier_cmd_queue: test_soldier_cmd_queue.c ../queen/soldier_cmd_queue.h ../common/downlink_ccm.h ../common/lora_ccm.h ../common/ccm_kat_vectors.h
	$(CC) $(CFLAGS) -o $@ test_soldier_cmd_queue.c

# [SEC.11] Host parity for SilkenNet::SeedDerivation. Uses OpenSSL
# libcrypto on host; firmware MCU side runs the same primitives via
# pure-C silken_sha256.h (FW.30; no mbedTLS). Same standard primitives →
# byte-identical (x0, y0, z0) for the same (K_seed, epoch_day) tuple.
$(BINDIR)/test_seed_derivation: test_seed_derivation.c ../common/lorenz_seed.h ../common/wall_time.h ../common/silken_sha256.h
	$(CC) $(CFLAGS) $(OPENSSL_CFLAGS) -o $@ test_seed_derivation.c $(OPENSSL_LIBS) -lm

# [FW.2] AES-128-CCM packet roundtrip — links libcrypto for the mock HAL.
$(BINDIR)/test_ccm: test_ccm.c hal_mock.h ../common/cryp_hal.h ../common/lora_ccm.h ../common/ccm_kat_vectors.h ../common/downlink_ccm.h ../common/fw_report.h ../common/reset_cause.h
	$(CC) $(CFLAGS) -ftrivial-auto-var-init=pattern $(OPENSSL_CFLAGS) -o $@ test_ccm.c $(OPENSSL_LIBS)

# [FW.2] On-target CCM self-test (POST) — host verification на моку блока AES за RM0461.
$(BINDIR)/test_ccm_selftest: test_ccm_selftest.c hal_mock.h ../common/cryp_hal.h ../common/lora_ccm.h ../common/ccm_selftest.h ../common/ccm_kat_vectors.h ../common/downlink_ccm.h ../common/downlink_ccm_open.h
	$(CC) $(CFLAGS) $(OPENSSL_CFLAGS) -o $@ test_ccm_selftest.c $(OPENSSL_LIBS)

# [FW.17 · 03_05 §2.5] Downlink-CCM: адресні команди Rails → Солдат (libcrypto-мок).
$(BINDIR)/test_downlink_ccm: test_downlink_ccm.c hal_mock.h ../common/cryp_hal.h ../common/lora_ccm.h ../common/downlink_ccm.h ../common/downlink_ccm_open.h ../common/ccm_selftest.h ../common/ccm_kat_vectors.h
	$(CC) $(CFLAGS) $(OPENSSL_CFLAGS) -o $@ test_downlink_ccm.c $(OPENSSL_LIBS)

# [FW.2] Queen RX route + 31B-запис — pure (golden-звірка проти KAT-констант).
$(BINDIR)/test_queen_rx_route: test_queen_rx_route.c ../queen/rx_route.h ../queen/cifo_cache.h ../common/queen_attest.h ../queen/coap_pdu.h ../queen/lora_rx_ring.h ../common/lora_ccm.h ../common/ccm_kat_vectors.h ../common/downlink_ccm.h \
                              ../common/ota_seal_wire.h ../common/ota_rerequest_wire.h ../common/ttl_byte.h ../common/wall_time.h ../common/device_event.h
	$(CC) $(CFLAGS) -o $@ test_queen_rx_route.c

$(BINDIR)/test_helium_sos: test_helium_sos.c ../queen/helium_sos.h ../queen/queen_time.h
	$(CC) $(CFLAGS) -o $@ test_helium_sos.c

$(BINDIR)/test_soft_timer: test_soft_timer.c ../queen/lorawan_glue/soft_timer.c ../queen/lorawan_glue/soft_timer.h ../queen/lorawan_glue/systime.c ../queen/lorawan_glue/systime.h
	$(CC) $(CFLAGS) -o $@ test_soft_timer.c ../queen/lorawan_glue/soft_timer.c ../queen/lorawan_glue/systime.c

# [ARCH.34] Vendored LoRaMac-node TU-и + owned glue (профіль lorawan_conf.h:
# EU868/ClassA/soft-se). Той самий список піде в ARM hal-lane (CMake).
LORAWAN_MW   = ../extern/stm32-mw-lorawan
LORAWAN_INC  = -I../queen/lorawan_glue -I../queen -I../common \
               -I$(LORAWAN_MW)/Mac -I$(LORAWAN_MW)/Mac/Region -I$(LORAWAN_MW)/Crypto \
               -I$(LORAWAN_MW)/LmHandler -I$(LORAWAN_MW)/LmHandler/Packages \
               -I$(LORAWAN_MW)/Utilities -I../extern/subghz-phy/radio_driver
LORAWAN_SRCS = $(LORAWAN_MW)/Mac/LoRaMac.c $(LORAWAN_MW)/Mac/LoRaMacAdr.c \
               $(LORAWAN_MW)/Mac/LoRaMacClassB.c $(LORAWAN_MW)/Mac/LoRaMacCommands.c \
               $(LORAWAN_MW)/Mac/LoRaMacConfirmQueue.c $(LORAWAN_MW)/Mac/LoRaMacCrypto.c \
               $(LORAWAN_MW)/Mac/LoRaMacParser.c $(LORAWAN_MW)/Mac/LoRaMacSerializer.c \
               $(LORAWAN_MW)/Mac/Region/Region.c $(LORAWAN_MW)/Mac/Region/RegionCommon.c \
               $(LORAWAN_MW)/Mac/Region/RegionEU868.c \
               $(LORAWAN_MW)/Crypto/soft-se.c $(LORAWAN_MW)/Crypto/cmac.c \
               $(LORAWAN_MW)/Crypto/lorawan_aes.c \
               $(LORAWAN_MW)/LmHandler/LmHandler.c $(LORAWAN_MW)/LmHandler/NvmDataMgmt.c \
               $(LORAWAN_MW)/LmHandler/Packages/LmhpCompliance.c \
               $(LORAWAN_MW)/LmHandler/Packages/LmhpPackagesRegistration.c \
               $(LORAWAN_MW)/Utilities/utilities.c \
               ../queen/lorawan_glue/soft_timer.c ../queen/lorawan_glue/systime.c \
               ../queen/lorawan_glue/lora_info.c ../queen/lorawan_glue/helium_mac.c \
               ../common/flash_kv.c

# -DAES_DEC_PREKEYED: лише для цього бінаря — мок-LNS ШИФРУЄ JoinAccept
# AES-decrypt-ом (девайс відновлює encrypt-ом), а девайсова половина стека
# decrypt-у не потребує ніде, тож vendored lorawan_aes.h тримає його #if 0.
# -lm: RegionCommon.c кличе floor() — під -O0 (coverage lane) компілятор НЕ
# інлайнить його як builtin (як на -O1/-O2), тож libm лінкується явно.
$(BINDIR)/test_helium_mac_smoke: test_helium_mac_smoke.c $(LORAWAN_SRCS) ../queen/helium_sos.h ../common/lora_phy.h
	$(CC) $(CFLAGS) -Wno-unused-parameter -DAES_DEC_PREKEYED $(LORAWAN_INC) -o $@ test_helium_mac_smoke.c $(LORAWAN_SRCS) -lm

# [ARCH.42] On-target ECB/CBC self-test (ARCH.42 transitional paths) —
# host verification на моку блока AES за RM0461 (HAL_MOCK_SYM_ENABLED).
$(BINDIR)/test_sym_selftest: test_sym_selftest.c hal_mock.h ../common/cryp_hal.h ../common/lora_ccm.h ../common/sym_selftest.h ../common/sym_kat_vectors.h
	$(CC) $(CFLAGS) $(OPENSSL_CFLAGS) -o $@ test_sym_selftest.c $(OPENSSL_LIBS)

clean:
	rm -f $(BINDIR)/test_queen $(BINDIR)/test_soldier $(BINDIR)/test_ota_seal $(BINDIR)/test_bio_contract \
	      $(BINDIR)/test_logmel $(BINDIR)/test_encryption \
	      $(BINDIR)/test_seed_derivation $(BINDIR)/test_ccm $(BINDIR)/test_downlink_ccm $(BINDIR)/test_ccm_selftest \
	      $(BINDIR)/test_sym_selftest $(BINDIR)/test_queen_attest \
	      $(BINDIR)/test_queen_rx_route $(BINDIR)/test_helium_sos \
	      $(BINDIR)/test_soft_timer $(BINDIR)/test_helium_mac_smoke \
	      $(BINDIR)/test_at_engine $(BINDIR)/test_uart_rx_ring \
	      $(BINDIR)/test_flash_kv $(BINDIR)/test_flash_kv_model $(BINDIR)/test_flash_ring $(BINDIR)/test_cifo_ring $(BINDIR)/test_flash_ota $(BINDIR)/test_logger_journal $(BINDIR)/test_torn_bench $(BINDIR)/test_pot_dendro \
	      $(BINDIR)/test_pull_mac \
	      $(BINDIR)/test_key_ratchet $(BINDIR)/test_soldier_cmd_queue \
	      $(BINDIR)/test_bme280 $(BINDIR)/test_ds18b20 $(BINDIR)/test_audio_model \
	      $(BINDIR)/test_tdma_schedule $(BINDIR)/test_cad_sniff \
	      $(BINDIR)/test_lora_phy $(BINDIR)/test_tx_duty $(BINDIR)/test_standby_wake $(BINDIR)/test_rtc_source \
	      *.gcno *.gcda *.gcov coverage_raw.txt
	rm -rf $(BINDIR)/*.dSYM

# [FW.26] CI gate — Static RAM budget check (.bss + .data ≤ 50 KB).
#
# STM32WLE5JC має 64 KB SRAM. Виміряний леджер (2026-06-11) — One-Home у
# 03_01 §3 + firmware/scripts/check_ram_budget.sh (хедер): mruby-куча 38 392 Б
# (FW.55, не «~4 KB»-міф) + stack 12 288 + статика; tensor arena з HW.30 на
# Солдат не лягає. АВТОРИТЕТНИЙ гейт статики — CI `[FW.26] ARM static-RAM`
# (--hal-objects, реальні .obj обох main.c); цей host-гейт лишається швидким
# локальним проксі проти тихої регресії СТАТИКИ (нові buffers, EMA-вікна,
# OTA масиви) — його поріг свідомо грубий.
#
# Використовуємо host `size` проти host-тест build як ПЛАЦХОЛЬДЕР, доки
# lab build з arm-none-eabi-size не активний. Host build містить ті ж
# глобальні буфери (OTA chunk map etc.), що і firmware build, тому
# регресія тут = регресія на target.
#
# Threshold 51200 bytes = 50 KB (ділимо 64 KB SRAM на буфери і кошти
# виконання, залишаючи runtime ~14 KB запасу). Перевищення → exit 1.
SIZE_LIMIT_BYTES ?= 51200
# [TEST.1] Coverage-lane host-тестів — ВИДИМІСТЬ дір, не гейт.
# Інструментована перебудова (--coverage, -O0 щоб інлайн не з'їдав рядки) +
# прогін усієї сюїти + gcov-звіт по owned-модулях (../common, ../queen,
# ../soldier — і .c, і header-only через атрибуцію в TU, що їх включає;
# для header'а з кількох TU береться найкращий показник). Свідомо ПОЗА
# звітом: test_*.c самі по собі, hal_mock, ../extern (чужий код). Межі
# host-лейну чесні (04_06 §B.1.1): звіт міряє заголовки, які кличуть сюїти; самого
# main.c gcov не бачить — хост його не компілює.
# GCOV: gcc-gcov на CI (Linux), на macOS /usr/bin/gcov = llvm-cov шим.
GCOV ?= gcov

coverage:
	@$(MAKE) clean >/dev/null
	@echo "[TEST.1] Інструментована збірка + прогін host-сюїти (--coverage -O0)…"
	@$(MAKE) all CFLAGS="-Wall -Wextra -Wpedantic -std=c11 -I. -O0 --coverage" >/dev/null
	@rm -f coverage_raw.txt
	@for g in *.gcda; do $(GCOV) "$$g" >> coverage_raw.txt 2>/dev/null || true; done
	@echo ""
	@echo "[TEST.1] Покриття owned-модулів (рядки):"
	@echo "─────────────────────────────────────────────────────────────"
	@awk "/^File '/ { f=\$$0; sub(/^File '/,\"\",f); sub(/'\$$/,\"\",f) } \
	     /^Lines executed:/ && f ~ /\.\.\/(common|queen|soldier)\// { \
	       split(\$$0,a,\":\"); split(a[2],b,\"% of \"); \
	       if (!(f in pct) || b[1]+0 > pct[f]) { pct[f]=b[1]+0; n[f]=b[2]+0 } f=\"\" } \
	     END { for (x in pct) printf \"  %6.2f%%  %5d рядків  %s\n\", pct[x], n[x], x }" \
	     coverage_raw.txt | sort -k4
	@echo "─────────────────────────────────────────────────────────────"
	@echo "Анотовані *.gcov поряд (рядок-у-рядок); прибрати: make clean."

# [TEST.5] Динамічна memory-safety смуга — ASan + UBSan re-instrumented rebuild.
# Закриває OpenSSF `dynamic_analysis_unsafe`: проєкт везе memory-unsafe C, тож
# статичного cppcheck (firmware_lint) + `-Wall` НЕ досить — ця смуга реально
# ВИКОНУЄ кожен host-тест під AddressSanitizer (heap/stack/global overflow,
# use-after-free/return, double-free) + UBSanitizer (signed-overflow, OOB-shift,
# misalign/null-deref). Той самий re-instrumented-rebuild ідіом, що й `coverage:`
# — оверрайд CFLAGS на рекурсивному $(MAKE) all (libcrypto/-I монокіфера
# дописуються per-target, тому sanitizer-CFLAGS компонуються чисто).
# detect_leaks=0 свідомо: OpenSSL one-time global init (test_encryption,
# test_queen_attest) ніколи не звільняється за дизайном (короткоживучі тести не
# кличуть OPENSSL_cleanup) → LSAN-«still reachable» = хибнопозитив, не buffer-баг;
# критерій цілить overwrites/UAF/UB, які ASan+UBSan покривають (Monocypher heap
# не алокує). macOS clang без LSAN → прапор no-op локально, дієвий на Linux CI.
ASAN_CFLAGS = -Wall -Wextra -Wpedantic -std=c11 -I. -O1 -g \
              -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer

asan:
	@$(MAKE) clean >/dev/null
	@echo "[TEST.5] ASan+UBSan re-instrumented build + прогін усієї host-сюїти…"
	@ASAN_OPTIONS=halt_on_error=1:abort_on_error=1:detect_leaks=0 \
	 UBSAN_OPTIONS=halt_on_error=1:abort_on_error=1:print_stacktrace=1 \
	 $(MAKE) all CFLAGS="$(ASAN_CFLAGS)"
	@echo "✅ TEST.5: уся host-сюїта чиста під AddressSanitizer + UBSanitizer."
	@$(MAKE) clean >/dev/null   # ASAN shadow/redzone роздуває .bss/.data → прибрати за собою, інакше наступний size-check міряє інструментовані бінарники й рве 50KB-бюджет

SIZE_TOOL ?= size

size-check: $(BINDIR)/test_soldier $(BINDIR)/test_queen
	@echo "[FW.26] Static RAM budget check (.bss + .data ≤ 50 KB)"
	@echo "──────────────────────────────────────────────────────"
	@$(SIZE_TOOL) $(BINDIR)/test_soldier $(BINDIR)/test_queen
	@echo "──────────────────────────────────────────────────────"
	@for bin in $(BINDIR)/test_soldier $(BINDIR)/test_queen; do \
	  total=$$($(SIZE_TOOL) -B "$$bin" 2>/dev/null | awk 'NR==2 {print $$2 + $$3}'); \
	  if [ -z "$$total" ]; then \
	    total=$$($(SIZE_TOOL) "$$bin" | awk 'NR==2 {print $$2 + $$3}'); \
	  fi; \
	  printf "  %-50s %8d bytes (.bss + .data)\n" "$$bin" "$$total"; \
	  if [ "$$total" -gt "$(SIZE_LIMIT_BYTES)" ]; then \
	    echo "❌ FAIL: $$bin exceeds $(SIZE_LIMIT_BYTES) bytes (.bss + .data = $$total)"; \
	    echo "   Reduce static buffers or refactor to stack/heap before merging."; \
	    exit 1; \
	  fi; \
	done
	@echo "✅ All binaries within 50 KB static RAM budget."
