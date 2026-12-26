// SPDX-License-Identifier: GPL-2.0-only
#include <crypto/internal/scompress.h>
#include <linux/init.h>
#include <linux/lz4k_oplus.h>
#include <linux/module.h>
#include <linux/vmalloc.h>

static void *lz4k_oplus_alloc_ctx(void)
{
	void *ctx = vmalloc(PAGE_SIZE * 2);

	return ctx ?: ERR_PTR(-ENOMEM);
}

static void lz4k_oplus_free_ctx(void *ctx)
{
	vfree(ctx);
}

static int lz4k_oplus_scompress(struct crypto_scomp *tfm, const u8 *src,
				unsigned int slen, u8 *dst,
				unsigned int *dlen, void *ctx)
{
	int out_len = lz4k_compress(ctx, src, dst, slen, *dlen);

	if (out_len < 0)
		return -EINVAL;
	*dlen = out_len;
	return 0;
}

static int lz4k_oplus_sdecompress(struct crypto_scomp *tfm, const u8 *src,
				  unsigned int slen, u8 *dst,
				  unsigned int *dlen, void *ctx)
{
	int out_len = lz4k_decompress(src, dst, slen, *dlen);

	if (out_len <= 0)
		return -EINVAL;
	*dlen = out_len;
	return 0;
}

static struct scomp_alg lz4k_oplus_scomp = {
	.streams = {
		.alloc_ctx = lz4k_oplus_alloc_ctx,
		.free_ctx = lz4k_oplus_free_ctx,
	},
	.compress = lz4k_oplus_scompress,
	.decompress = lz4k_oplus_sdecompress,
	.base = {
		.cra_name = "lz4k_oplus",
		.cra_driver_name = "lz4k_oplus-scomp",
		.cra_module = THIS_MODULE,
	},
};

static int __init lz4k_oplus_mod_init(void)
{
	return crypto_register_scomp(&lz4k_oplus_scomp);
}

static void __exit lz4k_oplus_mod_fini(void)
{
	crypto_unregister_scomp(&lz4k_oplus_scomp);
}

module_init(lz4k_oplus_mod_init);
module_exit(lz4k_oplus_mod_fini);

MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("LZ4K OPLUS compression algorithm");
MODULE_ALIAS_CRYPTO("lz4k_oplus");
