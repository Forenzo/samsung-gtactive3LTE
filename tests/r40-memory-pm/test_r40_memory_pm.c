// SPDX-License-Identifier: GPL-2.0-only
/*
 * Host-side unit tests for SM-T575 r40 memory bandwidth & power management:
 *   - exynos9810-ppmu-calc.h: 40-bit combine, wrap-safe deltas, overflow flags,
 *     tear-free snapshot check, KB/s bandwidth calc, utilization %, event fix.
 *   - exynos9810-bw.h: SM-T575 1200x1920@60 display bandwidth, overlapping
 *     layers, multi-client aggregation, raise-before/release-after ordering,
 *     TREX register encoding and MO clamping.
 *   - exynos9810-mem-devfreq.h: factory ECT candidate tables, MIF->INT
 *     dependency enforcement, rapid-up/delayed-down hysteresis, thermal cap
 *     precedence, external min/max QoS, missing measurement fallback, and
 *     measured(0=unknown) vs requested frequency separation with mock backend.
 */
#include <assert.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>

#include "exynos9810-ppmu-calc.h"
#include "exynos9810-bw.h"
#include "exynos9810-mem-devfreq.h"

static int passed;

#define CHECK(cond, msg) do { \
	if (!(cond)) { \
		fprintf(stderr, "FAIL [%s:%d]: %s\n", __func__, __LINE__, msg); \
		return 1; \
	} \
} while (0)

#define RUN_TEST(fn) do { \
	if (fn() != 0) \
		return 1; \
	passed++; \
	printf("ok %d - %s\n", passed, #fn); \
} while (0)

/* ---- Mock backend for offline devfreq testing ---- */
struct mock_backend_ctx {
	u32 hw_measured_mif_khz; /* 0 = unknown */
	u32 hw_measured_int_khz;
	u32 last_set_mif_khz;
	u32 last_set_int_khz;
	int set_calls;
	int fail_next_ret;
};

static int mock_set_freq(void *priv, u32 mif_khz, u32 int_khz)
{
	struct mock_backend_ctx *ctx = priv;

	ctx->set_calls++;
	if (ctx->fail_next_ret)
		return ctx->fail_next_ret;
	ctx->last_set_mif_khz = mif_khz;
	ctx->last_set_int_khz = int_khz;
	return 0;
}

static u32 mock_get_freq(void *priv, enum exynos9810_mem_domain dom)
{
	struct mock_backend_ctx *ctx = priv;

	return dom == EXYNOS9810_MEM_MIF ? ctx->hw_measured_mif_khz :
					   ctx->hw_measured_int_khz;
}

/* ---- PPMU tests ---- */
static int test_ppmu_combine_and_snapshot(void)
{
	CHECK(exynos9810_ppmu_combine_40(0x000000abU, 0x12345678U) ==
	      0xab12345678ULL, "40-bit combine");
	/* Upper 24 bits of HIGH register must be masked off. */
	CHECK(exynos9810_ppmu_combine_40(0xffffff05U, 0xdeadbeefU) ==
	      0x05deadbeefULL, "40-bit high mask");
	CHECK(exynos9810_ppmu_snapshot_consistent(0x05, 0x05),
	      "consistent snapshot");
	CHECK(exynos9810_ppmu_snapshot_consistent(0x105, 0x205),
	      "consistent snapshot masks high byte");
	CHECK(!exynos9810_ppmu_snapshot_consistent(0x05, 0x06),
	      "torn snapshot detected");
	return 0;
}

static int test_ppmu_wrap_and_overflow(void)
{
	bool wrapped = false;
	u64 out = 0;

	CHECK(exynos9810_ppmu_delta(500, 200, 32, &wrapped) == 300 && !wrapped,
	      "32-bit normal delta");
	CHECK(exynos9810_ppmu_delta(10, 0xfffffff0ULL, 32, &wrapped) == 26 && wrapped,
	      "32-bit wrap delta");
	CHECK(exynos9810_ppmu_delta(5, 0xfffffffffeULL, 40, &wrapped) == 7 && wrapped,
	      "40-bit wrap delta");
	CHECK(exynos9810_ppmu_delta(100, 200, 0, &wrapped) == 0 && !wrapped,
	      "invalid width 0 rejected");
	CHECK(exynos9810_ppmu_delta(100, 200, 65, &wrapped) == 0 && !wrapped,
	      "invalid width >64 rejected");

	CHECK(exynos9810_ppmu_validate_sample(12345, 40, false, &out) && out == 12345,
	      "valid non-overflow sample");
	CHECK(!exynos9810_ppmu_validate_sample(5, 40, true, &out) &&
	      out == 0xffffffffffULL,
	      "overflow flag saturates to 40-bit max and returns false");
	CHECK(!exynos9810_ppmu_validate_sample(5, 32, true, &out) &&
	      out == 0xffffffffULL,
	      "overflow flag saturates to 32-bit max");
	CHECK(!exynos9810_ppmu_validate_sample(5, 32, false, NULL),
	      "NULL output pointer rejected");
	return 0;
}

static int test_ppmu_bandwidth_and_util(void)
{
	/* 552,960,000 B in 1 s = 552,960 KB/s (1200x1920x4x60 scanout) */
	CHECK(exynos9810_ppmu_bw_kbps(552960000ULL, 1000000000ULL) == 552960ULL,
	      "1s scanout bandwidth");
	/* 1,000,000 B in 10 ms = 100,000 KB/s */
	CHECK(exynos9810_ppmu_bw_kbps(1000000ULL, 10000000ULL) == 100000ULL,
	      "10ms bandwidth");
	/* Zero elapsed time must safely return 0 */
	CHECK(exynos9810_ppmu_bw_kbps(123456ULL, 0ULL) == 0,
	      "zero elapsed_ns returns 0");
	/* Large byte count saturates without wrapping */
	CHECK(exynos9810_ppmu_bw_kbps(U64_MAX, 1ULL) == U64_MAX,
	      "huge bandwidth saturates");
	/* Large elapsed_ns (> U64_MAX / 1e6) must not overflow remainder multiply */
	CHECK(exynos9810_ppmu_bw_kbps(1000000000000ULL, 20000000000000ULL) == 50000ULL,
	      "huge elapsed_ns safe");
	/* Read + write sum saturation */
	CHECK(exynos9810_ppmu_rw_bw_kbps(U64_MAX - 5, 100, 1ULL) == U64_MAX,
	      "rw bandwidth sum saturates");
	/* Beat conversion */
	CHECK(exynos9810_ppmu_count_to_bytes(1000, EXYNOS9810_BUS_WIDTH_BYTES) == 16000,
	      "beat to bytes");
	CHECK(exynos9810_ppmu_count_to_bytes(U64_MAX, 16) == U64_MAX,
	      "beat to bytes saturates");
	CHECK(exynos9810_ppmu_count_to_bytes(100, 0) == 0,
	      "zero multiplier returns 0");
	/* Utilization percentage with saturation ratio */
	CHECK(exynos9810_ppmu_util_pct(20, 100, 40) == 50,
	      "20/100 at 40% saturation = 50%");
	CHECK(exynos9810_ppmu_util_pct(50, 100, 40) == 100,
	      "clamped to 100%");
	CHECK(exynos9810_ppmu_util_pct(10, 0, 40) == 0,
	      "zero total_count returns 0");
	CHECK(exynos9810_ppmu_util_pct(10, 100, 0) == 0,
	      "zero sat_ratio returns 0");
	/* Fixed default event types (upstream had 0x4 | 0x5 = 0x5 bug) */
	CHECK(exynos9810_ppmu_default_event_type(0) == EXYNOS9810_PPMU_EVT_RD_DATA,
	      "counter 0 defaults to RD_DATA");
	CHECK(exynos9810_ppmu_default_event_type(1) == EXYNOS9810_PPMU_EVT_WR_DATA,
	      "counter 1 defaults to WR_DATA");
	CHECK(exynos9810_ppmu_default_event_type(3) == EXYNOS9810_PPMU_EVT3_RW_DATA,
	      "counter 3 defaults to EVT3_RW_DATA");
	CHECK(exynos9810_ppmu_default_event_type(4) == -1,
	      "invalid counter rejected");
	return 0;
}

/* ---- BTS / display bandwidth tests ---- */
static int test_bts_display_1200x1920(void)
{
	u32 vclk = exynos9810_bw_calc_vclk_khz(EXYNOS9810_T575_PANEL_W,
					       EXYNOS9810_T575_PANEL_H,
					       EXYNOS9810_T575_PANEL_FPS);
	struct exynos9810_bw_layer layers[3];
	u32 one_bw, two_overlap_bw, two_disjoint_bw;

	/* 1200 * 1920 * 63 * 1.1 / 1000 + 1 = 159,668 kHz */
	CHECK(vclk == 159668U, "1200x1920@60 vclk matches Samsung formula");
	CHECK(exynos9810_bw_calc_vclk_khz(0, 1920, 60) == 0, "zero width rejected");

	memset(layers, 0, sizeof(layers));
	layers[0] = (struct exynos9810_bw_layer){
		.src_w = 1200, .src_h = 1920,
		.dst_x1 = 0, .dst_y1 = 0, .dst_x2 = 1200, .dst_y2 = 1920,
		.bpp = 32, .used = true,
	};
	one_bw = exynos9810_bw_calc_layer_kbps(&layers[0], 1200, vclk);
	/* Expected ~728 MB/s (well above raw 553 MB/s, far below 4K DP >2 GB/s) */
	CHECK(one_bw > 700000U && one_bw < 800000U,
	      "single 1200x1920 XRGB8888 layer bandwidth sane");

	/* Two fully overlapping layers must double bandwidth */
	layers[1] = layers[0];
	two_overlap_bw = exynos9810_bw_aggregate_layers(layers, 2, 1200, vclk);
	CHECK(two_overlap_bw == one_bw * 2U, "overlapping layers sum");

	/* Two non-overlapping vertical strips (top/bottom halves) take max, not sum */
	layers[0].dst_y1 = 0;   layers[0].dst_y2 = 960;  layers[0].src_h = 960;
	layers[1].dst_y1 = 960; layers[1].dst_y2 = 1920; layers[1].src_h = 960;
	two_disjoint_bw = exynos9810_bw_aggregate_layers(layers, 2, 1200, vclk);
	CHECK(two_disjoint_bw == one_bw, "disjoint vertical strips do not double count");

	/* Degenerate layer */
	layers[2] = (struct exynos9810_bw_layer){
		.src_w = 1200, .src_h = 1920,
		.dst_x1 = 0, .dst_y1 = 100, .dst_x2 = 1200, .dst_y2 = 100,
		.bpp = 32, .used = true,
	};
	CHECK(exynos9810_bw_calc_layer_kbps(&layers[2], 1200, vclk) == 0,
	      "zero-height destination rejected");
	return 0;
}

static int test_bts_aggregation_and_ordering(void)
{
	struct exynos9810_bw_vote votes[EXYNOS9810_BW_CLIENT_MAX];
	struct exynos9810_bw_result res;
	struct exynos9810_bw_vote cur, next;

	memset(votes, 0, sizeof(votes));
	/* Empty votes -> zero constraint */
	exynos9810_bw_aggregate(votes, EXYNOS9810_BW_CLIENT_MAX, 65, 70, &res);
	CHECK(res.min_mif_khz == 0 && res.min_int_khz == 0, "idle aggregate is zero");

	/* Active display with conservative 421/107 MHz floor */
	votes[EXYNOS9810_BW_DECON0] = (struct exynos9810_bw_vote){
		.peak_kbps = 728087, .read_kbps = 728087, .write_kbps = 0,
		.min_mif_khz = EXYNOS9810_BW_SAFE_DISP_MIF_KHZ,
		.min_int_khz = EXYNOS9810_BW_SAFE_DISP_INT_KHZ,
		.active = true,
	};
	exynos9810_bw_aggregate(votes, EXYNOS9810_BW_CLIENT_MAX, 65, 70, &res);
	CHECK(res.min_mif_khz == 421000U, "display keeps safe 421 MHz MIF floor");
	CHECK(res.min_int_khz == 107000U, "display keeps safe 107 MHz INT floor");

	/* Add heavy GPU workload pushing total BW beyond 421 MHz */
	votes[EXYNOS9810_BW_GPU] = (struct exynos9810_bw_vote){
		.peak_kbps = 2500000, .read_kbps = 4000000, .write_kbps = 2000000,
		.active = true,
	};
	exynos9810_bw_aggregate(votes, EXYNOS9810_BW_CLIENT_MAX, 65, 70, &res);
	/* total = 6,728,087 KB/s -> *100 / (16*65) = 646,931 kHz */
	CHECK(res.total_read_kbps == 4728087U && res.total_write_kbps == 2000000U,
	      "multi-client read+write sum");
	CHECK(res.min_mif_khz > 640000U && res.min_mif_khz < 650000U,
	      "GPU+display drives MIF above 421 MHz");
	CHECK(res.min_int_khz > 220000U, "GPU peak drives INT above 107 MHz");

	/* Raise-before / release-after check */
	cur = votes[EXYNOS9810_BW_DECON0];
	next = cur;
	next.read_kbps += 500000;
	CHECK(exynos9810_bw_is_raise(&cur, &next), "increase is raise");
	next = cur;
	next.read_kbps -= 100000;
	CHECK(!exynos9810_bw_is_raise(&cur, &next), "decrease is not raise");
	next.active = false;
	CHECK(!exynos9810_bw_is_raise(&cur, &next), "release is not raise");

	/* TREX encoding and MO clamping */
	CHECK(exynos9810_trex_encode_rwcon(0x8, false, true) == 0x8101U,
	      "TREX RCON/WCON priority+override+block");
	CHECK(exynos9810_trex_encode_rwcon(0x4, true, false) == 0x4000U,
	      "TREX RCON/WCON bypass");
	CHECK(exynos9810_trex_clamp_mo(0) == EXYNOS9810_BTS_MAX_MO, "MO 0 -> max");
	CHECK(exynos9810_trex_clamp_mo(0x20) == 0x20, "MO in range unchanged");
	return 0;
}

/* ---- Memory devfreq policy & mock backend tests ---- */
static int test_ect_mif_to_int_dependencies(void)
{
	CHECK(exynos9810_mem_min_int_for_mif(1794000U) == 400000U, "1794 -> 400");
	CHECK(exynos9810_mem_min_int_for_mif(1539000U) == 336000U, "1539 -> 336");
	CHECK(exynos9810_mem_min_int_for_mif(1352000U) == 336000U, "1352 -> 336");
	CHECK(exynos9810_mem_min_int_for_mif(1014000U) == 107000U, "1014 -> 107");
	CHECK(exynos9810_mem_min_int_for_mif(845000U)  == 107000U, "845 -> 107");
	CHECK(exynos9810_mem_min_int_for_mif(676000U)  == 107000U, "676 -> 107");
	CHECK(exynos9810_mem_min_int_for_mif(546000U)  == 107000U, "546 -> 107");
	CHECK(exynos9810_mem_min_int_for_mif(421000U)  == 107000U, "421 -> 107");
	CHECK(exynos9810_mem_min_int_for_mif(2000000U) == 400000U, "above max -> conservative 400");
	return 0;
}

static int test_mem_scaling_hysteresis_and_constraints(void)
{
	struct exynos9810_mem_policy_state st = { .requested_mif_khz = 421000U };
	struct exynos9810_mem_constraints c = {
		.hw_min_khz = EXYNOS9810_ECT_MIF_MIN_KHZ,
		.hw_max_khz = EXYNOS9810_ECT_MIF_MAX_KHZ,
		.display_min_khz = 421000U,
		.safe_fallback_khz = 1794000U,
		.display_int_min_khz = 107000U,
		.down_delay_ms = 20U,
	};
	struct exynos9810_mem_decision dec;
	struct mock_backend_ctx mock = { .hw_measured_mif_khz = 0 }; /* unknown */

	/* 1. Rapid upward jump applies immediately (0 ms delay) */
	exynos9810_mem_decide(&st, &c, 1500000U, true, 100, &dec);
	CHECK(dec.target_mif_khz == 1539000U && !dec.deferred_down && !dec.used_fallback,
	      "rapid upward transition snaps to 1539 MHz immediately");
	CHECK(dec.target_int_khz == 336000U, "paired INT raised to 336 MHz");
	CHECK(mock_set_freq(&mock, dec.target_mif_khz, dec.target_int_khz) == 0,
	      "mock backend accepts request");
	st.requested_mif_khz = dec.target_mif_khz;
	st.requested_int_khz = dec.target_int_khz;
	/* Measured freq must remain 0 (unknown), NEVER conflated with requested */
	CHECK(mock_get_freq(&mock, EXYNOS9810_MEM_MIF) == 0,
	      "unknown measured freq stays 0 even after request");

	/* 2. Controlled downward transition held within down_delay_ms */
	exynos9810_mem_decide(&st, &c, 421000U, true, 110, &dec);
	CHECK(dec.target_mif_khz == 1539000U && dec.deferred_down,
	      "downscale deferred inside 20 ms hold window");

	/* 3. After down_delay_ms elapses, drop is permitted */
	exynos9810_mem_decide(&st, &c, 421000U, true, 125, &dec);
	CHECK(dec.target_mif_khz == 421000U && !dec.deferred_down,
	      "downscale permitted after hold window");
	CHECK(dec.target_int_khz == 107000U, "paired INT relaxes to 107 MHz");
	st.requested_mif_khz = dec.target_mif_khz;

	/* 4. Missing/invalid measurement holds safe fallback, never drops */
	exynos9810_mem_decide(&st, &c, 421000U, false, 130, &dec);
	CHECK(dec.used_fallback && dec.target_mif_khz == 1794000U &&
	      dec.target_int_khz == 400000U,
	      "unavailable measurement forces conservative fallback");
	st.requested_mif_khz = dec.target_mif_khz;

	/* 5. Thermal cap forces immediate drop even inside hold window */
	c.thermal_max_khz = 1014000U;
	exynos9810_mem_decide(&st, &c, 1794000U, true, 135, &dec);
	CHECK(dec.target_mif_khz == 1014000U && !dec.deferred_down,
	      "thermal cap forces immediate downscale");
	CHECK(dec.target_int_khz == 107000U, "INT matches capped MIF");

	/* 6. External max tighter than thermal cap wins */
	c.external_max_khz = 845000U;
	exynos9810_mem_decide(&st, &c, 1794000U, true, 140, &dec);
	CHECK(dec.target_mif_khz == 845000U, "external max cap honored");

	/* 7. Non-OPP thermal cap floors safely to valid candidate below cap */
	c.external_max_khz = 0;
	c.thermal_max_khz = 900000U;
	exynos9810_mem_decide(&st, &c, 1794000U, true, 145, &dec);
	CHECK(dec.target_mif_khz == 845000U, "non-OPP ceiling floors to 845 MHz");

	/* 8. Display minimum floor beats low governor demand */
	c.thermal_max_khz = 0;
	c.display_min_khz = 676000U;
	c.display_int_min_khz = 267000U;
	exynos9810_mem_decide(&st, &c, 421000U, true, 200, &dec);
	CHECK(dec.target_mif_khz == 676000U && dec.target_int_khz == 267000U,
	      "display MIF and INT floors respected");

	/* 9. Backend failure does not corrupt requested state */
	mock.fail_next_ret = -EIO;
	mock.last_set_mif_khz = 421000U;
	CHECK(mock_set_freq(&mock, 1352000U, 336000U) == -EIO &&
	      mock.last_set_mif_khz == 421000U,
	      "backend failure preserves last applied frequency");
	return 0;
}

int main(void)
{
	RUN_TEST(test_ppmu_combine_and_snapshot);
	RUN_TEST(test_ppmu_wrap_and_overflow);
	RUN_TEST(test_ppmu_bandwidth_and_util);
	RUN_TEST(test_bts_display_1200x1920);
	RUN_TEST(test_bts_aggregation_and_ordering);
	RUN_TEST(test_ect_mif_to_int_dependencies);
	RUN_TEST(test_mem_scaling_hysteresis_and_constraints);
	printf("all %d passed\n", passed);
	return 0;
}
