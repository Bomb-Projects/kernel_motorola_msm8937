#include <linux/module.h>
#include <linux/printk.h>
#include <linux/androidboot_mode.h>
/*
extern bool camera_legacy_enable;

	if (!camera_legacy_enable)
		return -ENODEV;
*/

bool camera_legacy_enable = false;

static int __init camera_legacy_init(void)
{
#if IS_ENABLED(CONFIG_PARSE_ANDROIDBOOT_MODE)
	if (androidboot_mode_get() != ANDROIDBOOT_MODE_NORMAL)
		return -ENODEV;
#endif

	camera_legacy_enable = true;
	if (camera_legacy_enable)
		pr_info("Enable Legacy Camera Stack.\n");

	return 0;
}

module_init(camera_legacy_init);
