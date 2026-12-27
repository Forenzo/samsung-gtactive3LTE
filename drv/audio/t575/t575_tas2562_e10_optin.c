// SPDX-License-Identifier: GPL-2.0-only
/*
 * SM-T575 E10+ opt-in PCM-triggered TAS2562 speaker component.
 *
 * Provenance:
 *   Evolved directly from the physically verified Nov 23 E9/E10 drivers:
 *     - drv/audio/t575/tas2562_e9_pcm_audible.c  (501.4 ms audible 440 Hz tone)
 *     - drv/audio/t575/tas2562_e10_preview.c     (2.005 s audible preview)
 *   Both completed with amplifier shutdown, allow_activation=N, GPM40-0 LOW,
 *   and exit status 0.
 *
 * Hardening over E10:
 *   - All state moved into per-device struct t575_tas2562_priv (no globals).
 *   - Generation counter (session_gen) prevents delayed work from a previous
 *     stream from racing with a new START or STOP/SUSPEND/PAUSE_PUSH.
 *   - Strict spinlock-protected SDZ transitions (GPM40-0 must be non-sleeping).
 *   - Permanent fault_latched lockout on any hardware fault (LIVE0/1, LATCH0/1),
 *     I2C error, or hrtimer cutoff until module reload.
 *   - Sequential PCM sessions allowed ONLY after a fault-free completed session
 *     with SDZ confirmed LOW; still bounded by max_session_ms (default 2000 ms,
 *     hard-capped at 5000 ms) via kernel hrtimer (software cutoff, NOT an
 *     external hardware watchdog IC).
 *   - Preserves E10 conservative gain (AMP_LEVEL=0x00, 8 dBV) and -45 dB DVC
 *     coefficient {0x00, 0x5c, 0x22, 0x4e}; automatic OC/OT retries disabled.
 *   - Default locked: allow_activation=false (0400).
 *   - Leaves RT5665 headset path (UAIF0 / hw:0,0) completely untouched.
 */

#include <linux/atomic.h>
#include <linux/delay.h>
#include <linux/gpio/consumer.h>
#include <linux/hrtimer.h>
#include <linux/i2c.h>
#include <linux/jiffies.h>
#include <linux/ktime.h>
#include <linux/module.h>
#include <linux/mutex.h>
#include <linux/of.h>
#include <linux/pm.h>
#include <linux/spinlock.h>
#include <linux/sysfs.h>
#include <linux/workqueue.h>
#include <sound/pcm.h>
#include <sound/soc.h>

#define TAS_PAGE            0x00
#define TAS_BOOK            0x7f
#define TAS_POWER           0x02
#define TAS_GAIN            0x03
#define TAS_GAIN_MASK       0x3e
#define TAS_GAIN_MIN        0x00 /* PB_CFG1 AMP_LEVEL=0x00: 8 dBV full-scale */
#define TAS_MISC            0x04
#define TAS_RETRY_MASK      0x30
#define TAS_MISC2           0x05
#define TAS_TDM_CFG2        0x08
#define TAS_TDM_DET         0x11
#define TAS_LIVE0           0x1f
#define TAS_LIVE1           0x20
#define TAS_LATCH0          0x24
#define TAS_LATCH1          0x25
#define TAS_INT_CLK         0x30
#define TAS_REVISION        0x7d

#define TAS_DVC_PAGE        0x02
#define TAS_DVC_FIRST       0x0c

#define TAS_POWER_SW_SHUTDOWN  0x0e /* SW shutdown, IV-sense disabled */
#define TAS_POWER_ACTIVE       0x0c /* Active, IV-sense disabled */
#define TAS_EXPECTED_REV       0x10
#define TAS_EXPECTED_TDM_DET   0x24

#define E10P_DEFAULT_SESSION_MS  2000U
#define E10P_HARD_MAX_SESSION_MS 5000U
#define E10P_WATCHDOG_MARGIN_MS   500U

static bool allow_activation;
module_param(allow_activation, bool, 0400);
MODULE_PARM_DESC(allow_activation,
		 "Enable opt-in bounded PCM-triggered speaker sessions (default: false)");

static unsigned int max_session_ms = E10P_DEFAULT_SESSION_MS;
module_param(max_session_ms, uint, 0400);
MODULE_PARM_DESC(max_session_ms,
		 "Maximum single speaker session duration in ms (clamped 1..5000, default: 2000)");

enum t575_amp_state {
	AMP_STATE_OFF = 0,
	AMP_STATE_PREFLIGHT,
	AMP_STATE_ACTIVE,
	AMP_STATE_FAULT_LATCHED,
	AMP_STATE_SUSPENDED,
};

static const char *t575_state_name(enum t575_amp_state s)
{
	switch (s) {
	case AMP_STATE_OFF:
		return "off";
	case AMP_STATE_PREFLIGHT:
		return "preflight";
	case AMP_STATE_ACTIVE:
		return "active";
	case AMP_STATE_FAULT_LATCHED:
		return "fault_latched";
	case AMP_STATE_SUSPENDED:
		return "suspended";
	default:
		return "unknown";
	}
}

struct t575_tas2562_priv {
	struct i2c_client *client;
	struct device *dev;
	struct gpio_desc *sdz;

	/* Serializes all I2C register programming and session transitions. */
	struct mutex op_lock;

	/* Serializes SDZ high/low transitions against atomic trigger/hrtimer. */
	spinlock_t gpio_lock;

	struct work_struct activate_work;
	struct hrtimer wd_timer;

	atomic_t pcm_running;
	atomic_t abort_latched;   /* Cleared on fresh PCM startup if !fault_latched */
	atomic_t fault_latched;   /* Sticky until module reload */
	atomic_t wd_expired;
	atomic_t session_gen;     /* Incremented on every STOP/suspend/shutdown/startup */
	atomic_t work_gen;        /* Generation captured when work was queued */

	bool suspended;
	enum t575_amp_state state;
	int last_error;
	unsigned int sessions_completed;
	unsigned int sessions_aborted;
	unsigned int last_active_ms;
};

static unsigned int t575_effective_session_ms(void)
{
	if (max_session_ms == 0)
		return 1;
	if (max_session_ms > E10P_HARD_MAX_SESSION_MS)
		return E10P_HARD_MAX_SESSION_MS;
	return max_session_ms;
}

static void t575_force_sdz_low_locked(struct t575_tas2562_priv *priv)
{
	if (priv->sdz && !gpiod_cansleep(priv->sdz))
		gpiod_set_value(priv->sdz, 0);
}

static void t575_force_sdz_low(struct t575_tas2562_priv *priv)
{
	unsigned long flags;

	spin_lock_irqsave(&priv->gpio_lock, flags);
	t575_force_sdz_low_locked(priv);
	spin_unlock_irqrestore(&priv->gpio_lock, flags);
}

static enum hrtimer_restart t575_wd_callback(struct hrtimer *timer)
{
	struct t575_tas2562_priv *priv =
		container_of(timer, struct t575_tas2562_priv, wd_timer);
	unsigned long flags;

	spin_lock_irqsave(&priv->gpio_lock, flags);
	t575_force_sdz_low_locked(priv);
	atomic_set(&priv->wd_expired, 1);
	atomic_set(&priv->abort_latched, 1);
	atomic_set(&priv->fault_latched, 1);
	spin_unlock_irqrestore(&priv->gpio_lock, flags);

	return HRTIMER_NORESTART;
}

static bool t575_session_still_valid(struct t575_tas2562_priv *priv, int my_gen)
{
	return atomic_read(&priv->session_gen) == my_gen &&
	       atomic_read(&priv->pcm_running) &&
	       !atomic_read(&priv->abort_latched) &&
	       !atomic_read(&priv->fault_latched) &&
	       !atomic_read(&priv->wd_expired);
}

static int t575_update_verified(struct i2c_client *client, u8 reg, u8 mask, u8 bits)
{
	int value, target, ret;

	value = i2c_smbus_read_byte_data(client, reg);
	if (value < 0)
		return value;

	target = (value & ~mask) | (bits & mask);
	ret = i2c_smbus_write_byte_data(client, reg, target);
	if (ret < 0)
		return ret;

	value = i2c_smbus_read_byte_data(client, reg);
	if (value < 0)
		return value;

	return value == target ? 0 : -EIO;
}

static int t575_configure_safe_shutdown(struct i2c_client *client)
{
	static const u8 dvc_minus_45db[] = { 0x00, 0x5c, 0x22, 0x4e };
	int ret, value, target, i;

	value = i2c_smbus_read_byte_data(client, TAS_POWER);
	if (value != TAS_POWER_SW_SHUTDOWN)
		return value < 0 ? value : -EIO;

	/* Lowest documented analog gain (AMP_LEVEL=0x00, 8 dBV full-scale). */
	value = i2c_smbus_read_byte_data(client, TAS_GAIN);
	if (value < 0)
		return value;
	target = (value & ~TAS_GAIN_MASK) | TAS_GAIN_MIN;
	ret = i2c_smbus_write_byte_data(client, TAS_GAIN, target);
	if (ret < 0)
		return ret;
	value = i2c_smbus_read_byte_data(client, TAS_GAIN);
	if (value != target)
		return value < 0 ? value : -EIO;

	/* Program -45 dB digital volume attenuation MSB-first with readback. */
	ret = i2c_smbus_write_byte_data(client, TAS_PAGE, TAS_DVC_PAGE);
	if (ret < 0)
		return ret;
	for (i = 0; i < ARRAY_SIZE(dvc_minus_45db); i++) {
		ret = i2c_smbus_write_byte_data(client, TAS_DVC_FIRST + i,
						dvc_minus_45db[i]);
		if (ret < 0)
			return ret;
	}
	for (i = 0; i < ARRAY_SIZE(dvc_minus_45db); i++) {
		value = i2c_smbus_read_byte_data(client, TAS_DVC_FIRST + i);
		if (value != dvc_minus_45db[i])
			return value < 0 ? value : -EIO;
	}

	ret = i2c_smbus_write_byte_data(client, TAS_PAGE, 0);
	if (ret < 0)
		return ret;

	/* Disable automatic overcurrent / overtemperature retries. */
	ret = t575_update_verified(client, TAS_MISC, TAS_RETRY_MASK, 0);
	if (ret)
		return ret;

	/* 32-bit receive words in 32-bit slots (matches UAIF1 S32_LE). */
	ret = t575_update_verified(client, TAS_TDM_CFG2, 0x0f, 0x0e);
	if (ret)
		return ret;

	/* Immediate hardware shutdown; disable optional clock-dependent power. */
	ret = t575_update_verified(client, TAS_MISC2, 0xc0, 0x40);
	if (ret)
		return ret;

	ret = t575_update_verified(client, TAS_INT_CLK, 0x80, 0);
	if (ret)
		return ret;

	value = i2c_smbus_read_byte_data(client, TAS_POWER);
	if (value != TAS_POWER_SW_SHUTDOWN)
		return value < 0 ? value : -EIO;

	return 0;
}

static int t575_monitor_faults_and_clock(struct i2c_client *client, bool *hw_fault)
{
	static const u8 fault_regs[] = {
		TAS_LIVE0, TAS_LIVE1, TAS_LATCH0, TAS_LATCH1
	};
	int i, value;

	for (i = 0; i < ARRAY_SIZE(fault_regs); i++) {
		value = i2c_smbus_read_byte_data(client, fault_regs[i]);
		if (value < 0) {
			*hw_fault = true;
			return value;
		}
		if (value) {
			dev_err(&client->dev,
				"TAS2562 fault register 0x%02x = 0x%02x\n",
				fault_regs[i], value);
			*hw_fault = true;
			return -EIO;
		}
	}

	value = i2c_smbus_read_byte_data(client, TAS_TDM_DET);
	if (value < 0) {
		*hw_fault = true;
		return value;
	}
	if ((value & 0x7f) != TAS_EXPECTED_TDM_DET)
		return -EAGAIN;

	return 0;
}

static int t575_run_bounded_session(struct t575_tas2562_priv *priv, int my_gen)
{
	struct i2c_client *client = priv->client;
	unsigned int session_ms = t575_effective_session_ms();
	unsigned int wd_ms = session_ms + E10P_WATCHDOG_MARGIN_MS;
	unsigned long start_jiffies, deadline;
	unsigned long irqflags;
	bool hw_fault = false;
	int ret, value, i, matches = 0;

	if (!allow_activation)
		return -EPERM;

	if (priv->suspended || atomic_read(&priv->fault_latched))
		return -EPERM;

	if (!t575_session_still_valid(priv, my_gen))
		return -ECANCELED;

	priv->state = AMP_STATE_PREFLIGHT;
	atomic_set(&priv->wd_expired, 0);

	/* Ensure clean reset pulse before releasing SDZ. */
	t575_force_sdz_low(priv);
	usleep_range(10000, 12000);

	/* Only place where SDZ transitions HIGH; serialized with STOP/suspend. */
	spin_lock_irqsave(&priv->gpio_lock, irqflags);
	if (!t575_session_still_valid(priv, my_gen) || priv->suspended) {
		spin_unlock_irqrestore(&priv->gpio_lock, irqflags);
		return -ECANCELED;
	}
	gpiod_set_value(priv->sdz, 1);
	spin_unlock_irqrestore(&priv->gpio_lock, irqflags);
	usleep_range(5000, 6000);

	ret = i2c_smbus_write_byte_data(client, TAS_PAGE, 0);
	if (ret < 0)
		goto out_fault;
	ret = i2c_smbus_write_byte_data(client, TAS_BOOK, 0);
	if (ret < 0)
		goto out_fault;

	value = i2c_smbus_read_byte_data(client, TAS_REVISION);
	if (value != TAS_EXPECTED_REV) {
		ret = value < 0 ? value : -ENODEV;
		goto out_fault;
	}

	ret = t575_configure_safe_shutdown(client);
	if (ret)
		goto out_fault;

	/* Require 10/10 clean fault + clock matches before enabling output stage. */
	for (i = 0; i < 10; i++) {
		if (!t575_session_still_valid(priv, my_gen)) {
			ret = -ECANCELED;
			goto out_off;
		}
		value = i2c_smbus_read_byte_data(client, TAS_POWER);
		if (value != TAS_POWER_SW_SHUTDOWN) {
			ret = value < 0 ? value : -EIO;
			goto out_fault;
		}
		ret = t575_monitor_faults_and_clock(client, &hw_fault);
		if (hw_fault)
			goto out_fault;
		if (ret == 0)
			matches++;
		msleep(20);
	}
	if (matches != 10) {
		ret = -EAGAIN;
		goto out_off;
	}

	/* Arm independent kernel hrtimer cutoff before writing active mode. */
	hrtimer_start(&priv->wd_timer, ms_to_ktime(wd_ms), HRTIMER_MODE_REL);

	if (!t575_session_still_valid(priv, my_gen) || !hrtimer_active(&priv->wd_timer)) {
		ret = atomic_read(&priv->wd_expired) ? -ETIMEDOUT : -ECANCELED;
		goto out_cancel;
	}

	ret = i2c_smbus_write_byte_data(client, TAS_POWER, TAS_POWER_ACTIVE);
	if (ret < 0) {
		hw_fault = true;
		goto out_cancel;
	}

	if (atomic_read(&priv->wd_expired) || !hrtimer_active(&priv->wd_timer)) {
		ret = -ETIMEDOUT;
		hw_fault = true;
		goto out_cancel;
	}

	value = i2c_smbus_read_byte_data(client, TAS_POWER);
	if (value != TAS_POWER_ACTIVE) {
		ret = value < 0 ? value : -EIO;
		hw_fault = true;
		goto out_cancel;
	}

	start_jiffies = jiffies;
	deadline = start_jiffies + msecs_to_jiffies(session_ms);
	priv->state = AMP_STATE_ACTIVE;
	dev_info(priv->dev, "E10+: bounded %u ms speaker session STARTED (gen=%d)\n",
		 session_ms, my_gen);

	while (time_before(jiffies, deadline)) {
		if (!t575_session_still_valid(priv, my_gen)) {
			ret = atomic_read(&priv->wd_expired) ? -ETIMEDOUT : -ECANCELED;
			goto out_cancel;
		}

		ret = t575_monitor_faults_and_clock(client, &hw_fault);
		if (ret) {
			if (ret == -EAGAIN)
				ret = -EIO;
			goto out_cancel;
		}

		value = i2c_smbus_read_byte_data(client, TAS_POWER);
		if (value != TAS_POWER_ACTIVE) {
			ret = value < 0 ? value : -EIO;
			hw_fault = true;
			goto out_cancel;
		}

		msleep(5);
	}

	priv->last_active_ms = jiffies_to_msecs(jiffies - start_jiffies);
	ret = 0;

out_cancel:
	t575_force_sdz_low(priv);
	hrtimer_cancel(&priv->wd_timer);
	/* Never issue I2C writes after SDZ goes LOW. */
	if (atomic_read(&priv->wd_expired)) {
		ret = -ETIMEDOUT;
		hw_fault = true;
	}
	if (hw_fault)
		goto out_fault;
	goto out_off;

out_fault:
	t575_force_sdz_low(priv);
	hrtimer_cancel(&priv->wd_timer);
	atomic_set(&priv->fault_latched, 1);
	priv->state = AMP_STATE_FAULT_LATCHED;
	priv->last_error = ret;
	priv->sessions_aborted++;
	dev_err(priv->dev, "E10+: FAULT LATCHED (%d); amplifier forced OFF until reload\n",
		ret);
	return ret;

out_off:
	t575_force_sdz_low(priv);
	hrtimer_cancel(&priv->wd_timer);
	priv->last_error = ret;
	if (ret == 0) {
		priv->sessions_completed++;
		priv->state = AMP_STATE_OFF;
		dev_info(priv->dev,
			 "E10+: session COMPLETE (%u ms active, gen=%d); amplifier OFF\n",
			 priv->last_active_ms, my_gen);
	} else {
		priv->sessions_aborted++;
		priv->state = priv->suspended ? AMP_STATE_SUSPENDED : AMP_STATE_OFF;
		dev_info(priv->dev,
			 "E10+: session stopped (%d, gen=%d); amplifier OFF\n",
			 ret, my_gen);
	}
	return ret;
}

static void t575_activate_work(struct work_struct *work)
{
	struct t575_tas2562_priv *priv =
		container_of(work, struct t575_tas2562_priv, activate_work);
	int my_gen = atomic_read(&priv->work_gen);

	if (!t575_session_still_valid(priv, my_gen))
		return;

	mutex_lock(&priv->op_lock);
	t575_run_bounded_session(priv, my_gen);
	t575_force_sdz_low(priv);
	mutex_unlock(&priv->op_lock);
}

static int t575_pcm_startup(struct snd_pcm_substream *substream,
			    struct snd_soc_dai *dai)
{
	struct t575_tas2562_priv *priv = dev_get_drvdata(dai->dev);

	if (!priv)
		return -ENODEV;

	/* Reject opening the speaker DAI unless explicitly opted in. */
	if (!allow_activation) {
		t575_force_sdz_low(priv);
		return -EPERM;
	}

	if (atomic_read(&priv->fault_latched)) {
		t575_force_sdz_low(priv);
		return -EIO;
	}

	mutex_lock(&priv->op_lock);
	t575_force_sdz_low(priv);
	atomic_set(&priv->pcm_running, 0);
	atomic_set(&priv->abort_latched, 0);
	atomic_inc(&priv->session_gen);
	mutex_unlock(&priv->op_lock);

	return 0;
}

static int t575_pcm_trigger(struct snd_pcm_substream *substream,
			    int cmd, struct snd_soc_dai *dai)
{
	struct t575_tas2562_priv *priv = dev_get_drvdata(dai->dev);
	unsigned long flags;
	int gen;

	if (!priv)
		return -ENODEV;

	switch (cmd) {
	case SNDRV_PCM_TRIGGER_START:
	case SNDRV_PCM_TRIGGER_RESUME:
	case SNDRV_PCM_TRIGGER_PAUSE_RELEASE:
		if (!allow_activation || atomic_read(&priv->fault_latched))
			return -EPERM;
		spin_lock_irqsave(&priv->gpio_lock, flags);
		if (priv->suspended || atomic_read(&priv->fault_latched)) {
			spin_unlock_irqrestore(&priv->gpio_lock, flags);
			return -EPERM;
		}
		gen = atomic_inc_return(&priv->session_gen);
		atomic_set(&priv->work_gen, gen);
		atomic_set(&priv->abort_latched, 0);
		atomic_set(&priv->pcm_running, 1);
		spin_unlock_irqrestore(&priv->gpio_lock, flags);
		schedule_work(&priv->activate_work);
		return 0;

	case SNDRV_PCM_TRIGGER_STOP:
	case SNDRV_PCM_TRIGGER_SUSPEND:
	case SNDRV_PCM_TRIGGER_PAUSE_PUSH:
		spin_lock_irqsave(&priv->gpio_lock, flags);
		atomic_inc(&priv->session_gen);
		atomic_set(&priv->abort_latched, 1);
		atomic_set(&priv->pcm_running, 0);
		t575_force_sdz_low_locked(priv);
		spin_unlock_irqrestore(&priv->gpio_lock, flags);
		return 0;

	default:
		return -EINVAL;
	}
}

static void t575_pcm_shutdown(struct snd_pcm_substream *substream,
			      struct snd_soc_dai *dai)
{
	struct t575_tas2562_priv *priv = dev_get_drvdata(dai->dev);

	if (!priv)
		return;

	atomic_inc(&priv->session_gen);
	atomic_set(&priv->abort_latched, 1);
	atomic_set(&priv->pcm_running, 0);
	t575_force_sdz_low(priv);
	cancel_work_sync(&priv->activate_work);
	hrtimer_cancel(&priv->wd_timer);
	t575_force_sdz_low(priv);
}

static const struct snd_soc_dai_ops t575_e10p_ops = {
	.startup = t575_pcm_startup,
	.trigger = t575_pcm_trigger,
	.shutdown = t575_pcm_shutdown,
};

static struct snd_soc_dai_driver t575_e10p_dai = {
	.name = "tas2562-safeactive",
	.playback = {
		.stream_name = "Playback",
		.channels_min = 2,
		.channels_max = 2,
		.rates = SNDRV_PCM_RATE_48000,
		.formats = SNDRV_PCM_FMTBIT_S32_LE,
	},
	.ops = &t575_e10p_ops,
};

static const struct snd_soc_dapm_widget t575_e10p_widgets[] = {
	SND_SOC_DAPM_OUTPUT("OUT"),
};

static const struct snd_soc_component_driver t575_e10p_component = {
	.name = "tas2562-safeactive",
	.dapm_widgets = t575_e10p_widgets,
	.num_dapm_widgets = ARRAY_SIZE(t575_e10p_widgets),
};

/* Read-only sysfs telemetry for safe testing and audit scripts. */
static ssize_t state_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct t575_tas2562_priv *priv = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%s\n", t575_state_name(priv->state));
}
static DEVICE_ATTR_RO(state);

static ssize_t fault_latched_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct t575_tas2562_priv *priv = dev_get_drvdata(dev);

	return sysfs_emit(buf, "%d\n", atomic_read(&priv->fault_latched));
}
static DEVICE_ATTR_RO(fault_latched);

static ssize_t stats_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct t575_tas2562_priv *priv = dev_get_drvdata(dev);

	return sysfs_emit(buf,
			  "completed=%u aborted=%u last_error=%d last_active_ms=%u max_session_ms=%u\n",
			  priv->sessions_completed, priv->sessions_aborted,
			  priv->last_error, priv->last_active_ms,
			  t575_effective_session_ms());
}
static DEVICE_ATTR_RO(stats);

static struct attribute *t575_e10p_attrs[] = {
	&dev_attr_state.attr,
	&dev_attr_fault_latched.attr,
	&dev_attr_stats.attr,
	NULL,
};
ATTRIBUTE_GROUPS(t575_e10p);

static int t575_e10p_probe(struct i2c_client *client)
{
	struct device *dev = &client->dev;
	struct t575_tas2562_priv *priv;
	int ret;

	if (client->addr != 0x4c)
		return -ENODEV;

	if (!i2c_check_functionality(client->adapter, I2C_FUNC_SMBUS_BYTE_DATA))
		return -EOPNOTSUPP;

	priv = devm_kzalloc(dev, sizeof(*priv), GFP_KERNEL);
	if (!priv)
		return -ENOMEM;

	priv->sdz = devm_gpiod_get(dev, "shutdown", GPIOD_ASIS);
	if (IS_ERR(priv->sdz))
		return dev_err_probe(dev, PTR_ERR(priv->sdz),
				     "SDZ acquisition failed\n");

	if (gpiod_is_active_low(priv->sdz))
		return -EINVAL;

	if (gpiod_cansleep(priv->sdz))
		return -EOPNOTSUPP;

	ret = gpiod_direction_output(priv->sdz, 0);
	if (ret)
		return ret;

	priv->client = client;
	priv->dev = dev;
	priv->state = AMP_STATE_OFF;
	mutex_init(&priv->op_lock);
	spin_lock_init(&priv->gpio_lock);
	INIT_WORK(&priv->activate_work, t575_activate_work);
	hrtimer_setup(&priv->wd_timer, t575_wd_callback,
		      CLOCK_MONOTONIC, HRTIMER_MODE_REL);

	i2c_set_clientdata(client, priv);

	dev_info(dev,
		 "E10+: opt-in TAS2562 ready (allow_activation=%d, max_session_ms=%u, amp OFF)\n",
		 allow_activation, t575_effective_session_ms());

	return devm_snd_soc_register_component(dev, &t575_e10p_component,
					       &t575_e10p_dai, 1);
}

static void t575_e10p_shutdown(struct i2c_client *client)
{
	struct t575_tas2562_priv *priv = i2c_get_clientdata(client);

	if (!priv)
		return;

	atomic_inc(&priv->session_gen);
	atomic_set(&priv->abort_latched, 1);
	atomic_set(&priv->pcm_running, 0);
	t575_force_sdz_low(priv);
	cancel_work_sync(&priv->activate_work);
	hrtimer_cancel(&priv->wd_timer);
	t575_force_sdz_low(priv);
}

static int t575_e10p_suspend(struct device *dev)
{
	struct t575_tas2562_priv *priv = dev_get_drvdata(dev);
	unsigned long flags;

	spin_lock_irqsave(&priv->gpio_lock, flags);
	priv->suspended = true;
	atomic_inc(&priv->session_gen);
	atomic_set(&priv->abort_latched, 1);
	atomic_set(&priv->pcm_running, 0);
	t575_force_sdz_low_locked(priv);
	spin_unlock_irqrestore(&priv->gpio_lock, flags);

	cancel_work_sync(&priv->activate_work);
	hrtimer_cancel(&priv->wd_timer);

	mutex_lock(&priv->op_lock);
	t575_force_sdz_low(priv);
	if (!atomic_read(&priv->fault_latched))
		priv->state = AMP_STATE_SUSPENDED;
	mutex_unlock(&priv->op_lock);

	return 0;
}

static int t575_e10p_resume(struct device *dev)
{
	struct t575_tas2562_priv *priv = dev_get_drvdata(dev);

	mutex_lock(&priv->op_lock);
	t575_force_sdz_low(priv);
	priv->suspended = false;
	if (!atomic_read(&priv->fault_latched))
		priv->state = AMP_STATE_OFF;
	mutex_unlock(&priv->op_lock);

	return 0;
}

static DEFINE_SIMPLE_DEV_PM_OPS(t575_e10p_pm,
				t575_e10p_suspend, t575_e10p_resume);

static const struct of_device_id t575_e10p_of[] = {
	{ .compatible = "samsung,t575-tas2562-safeactive" },
	{ }
};
MODULE_DEVICE_TABLE(of, t575_e10p_of);

static struct i2c_driver t575_e10p_driver = {
	.driver = {
		.name = "t575-tas2562-safeactive",
		.of_match_table = t575_e10p_of,
		.pm = pm_sleep_ptr(&t575_e10p_pm),
		.dev_groups = t575_e10p_groups,
	},
	.probe = t575_e10p_probe,
	.remove = t575_e10p_shutdown,
	.shutdown = t575_e10p_shutdown,
};
module_i2c_driver(t575_e10p_driver);

MODULE_DESCRIPTION("SM-T575 E10+ hardened opt-in bounded TAS2562 speaker component");
MODULE_LICENSE("GPL");
