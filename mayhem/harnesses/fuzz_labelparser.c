/*
 * Storage-class label expressions (mfscommon/labelparser.c) — the text a user types into
 * `mfsscadmin create -K/-C/-A ...`, that mfsmount reads from mfsmount.cfg (preferedlabels), and that
 * mfsmetadump prints back from metadata. Parse the input; on success re-render every expression with
 * make_label_expr and evaluate it against a few label masks.
 */
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "labelparser.h"

int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size) {
	/* parse_label_expr takes a C string. Its real callers (mfsscadmin's parse_label_expr_nowhite,
	 * mfsmount's csorder) hand it a string inside a larger buffer, and the function peeks at
	 * exprstr[1] before looking at exprstr[0] (labelparser.c, the "-"/"~" shortcut), which for ""
	 * is one byte past the terminator. Give the string the same slack (a second NUL) so the
	 * fuzzer is not stopped by that one-byte peek on the empty input; every other read is
	 * still bounded by ASan. */
	char *str = malloc(size + 2);
	if (str == NULL) return 0;
	memcpy(str, data, size);
	str[size] = '\0';
	str[size + 1] = '\0';
	parser_data pd;
	memset(&pd, 0, sizeof(pd));
	if (parse_label_expr(str, &pd) >= 0) {
		static char out[LABELS_BUFF_SIZE];
		make_label_expr(out, &pd);
		for (uint32_t i = 0; i < pd.labelscnt && i < MAXLABELSCNT; i++) {
			(void)labelmask_matches_labelexpr(0, pd.labelexpr[i]);
			(void)labelmask_matches_labelexpr(0xFFFFFFFFU, pd.labelexpr[i]);
			(void)labelmask_matches_labelexpr(0x5A5A5A5AU, pd.labelexpr[i]);
		}
	}
	free(str);
	return 0;
}
