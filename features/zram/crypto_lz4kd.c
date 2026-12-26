// SPDX-License-Identifier: GPL-2.0-only
#include <crypto/internal/scompress.h>
#include <linux/init.h>
#include <linux/lz4kd.h>
#include <linux/module.h>
#include <linux/vmalloc.h>

static void *lz4kd_alloc_ctx(void)
{
	void *ctx = vmalloc(lz4kd_encode_state_bytes_min());

	return ctx ?: ERR_PTR(-ENOMEM);
}

static void lz4kd_free_ctx(void *ctx)
{
	vfree(ctx);
}

static int lz4kd_scompress(struct crypto_scomp *tfm, const u8 *src,
			   unsigned int slen, u8 *dst, unsigned int *dlen,
			   void *ctx)
{
	int out_len = lz4kd_encode(ctx, src, dst, slen, *dlen, 0);

	if (out_len < 0)
		return -EINVAL;
	*dlen = out_len;
	return 0;
}

static int lz4kd_sdecompress(struct crypto_scomp *tfm, const u8 *src,
			     unsigned int slen, u8 *dst, unsigned int *dlen,
			     void *ctx)
{
	int out_len = lz4kd_decode(src, dst, slen, *dlen);

	if (out_len <= 0)
		return -EINVAL;
	*dlen = out_len;
	return 0;
}

static struct scomp_alg lz4kd_scomp = {
	.streams = {
		.alloc_ctx = lz4kd_alloc_ctx,
		.free_ctx = lz4kd_free_ctx,
	},
	.compress = lz4kd_scompress,
	.decompress = lz4kd_sdecompress,
	.base = {
		.cra_name = "lz4kd",
		.cra_driver_name = "lz4kd-scomp",
		.cra_module = THIS_MODULE,
	},
};

static int __init lz4kd_mod_init(void)
{
	return crypto_register_scomp(&lz4kd_scomp);
}

static void __exit lz4kd_mod_fini(void)
{
	crypto_unregister_scomp(&lz4kd_scomp);
}

module_init(lz4kd_mod_init);
module_exit(lz4kd_mod_fini);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("LZ4KD compression algorithm");
MODULE_ALIAS_CRYPTO("lz4kd");
