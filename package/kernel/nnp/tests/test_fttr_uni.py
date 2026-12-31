"""Check the routed FTTR fallback before the NNP L2 destination validator."""
import argparse
import os
from pathlib import Path
import subprocess
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('source', type=Path, help='path to package/kernel/nnp/src')
src = parser.parse_args().source.resolve()
offload = (src / 'nnp_flow_offload.c').read_text(encoding='utf8')
start = offload.index('if (!has_redirect ||', offload.index('static int nnp_parse_cls_rule_ctx('))
route = offload[start:offload.index('memset(v2_nh,', start)]
assert route.count('nnp_ft_compile_l2_encap_actions(') == 1

harness = r'''
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "nnp_flow_table.h"
#include "nnp_abi.h"

typedef uint8_t u8;
#ifndef ETH_ALEN
#define ETH_ALEN 6
#endif

/* Run the actual redirect checks, MAC rewrite and L2 compiler call. */
static int routed(uint8_t port, bool rewrite, bool has_redirect) {
    struct {
        bool is_snat, is_dnat, is_snat66, is_dnat66;
        uint8_t out_port;
        struct nnp_ft_l2_action_acc l2;
    } acts = {.out_port = port, .l2.rewrite_mac = rewrite}, *pa = &acts;
    struct nnp_ft_nh_spec nh, *v1_nh = &nh;
    uint32_t eth_w[3] = {0};
    bool needs_nh = false;
    int ret;
''' + route + r'''
    assert(nh.dst_hw_port == port && needs_nh == rewrite);
    return 0;
}

int main(void) {
    struct nnp_ft_l2_action_acc a = {.rewrite_mac = 1};
    struct nnp_ft_nh_spec nh;
    bool need = false;
    const uint8_t uni = NNP_NNP_FTTR_UNI_PORT;
    assert(uni == 56);
    assert(routed(uni, true, true) == -EOPNOTSUPP);
    assert(routed(uni, false, true) == -EOPNOTSUPP);
    assert(routed(0, true, false) == -EOPNOTSUPP);
    /* UNI 56 is a bridge destination, not a valid routed next hop. */
    assert(nnp_ft_compile_l2_encap_actions(&a, uni, &nh, &need) == -EINVAL);
    assert(nnp_ft_compile_l2_encap_actions(NULL, uni, &nh, &need) == -EINVAL);
    assert(nnp_ft_compile_l2_encap_actions(&a, uni, NULL, &need) == -EINVAL);
    assert(nnp_ft_compile_l2_encap_actions(&a, uni, &nh, NULL) == -EINVAL);
    assert(nnp_ft_compile_l2_encap_actions(NULL, 0, &nh, &need) == -EINVAL);
    assert(nnp_ft_compile_l2_encap_actions(&a, 0, NULL, &need) == -EINVAL);
    assert(nnp_ft_compile_l2_encap_actions(&a, 0, &nh, NULL) == -EINVAL);
    for (unsigned p = 0; p <= 255; p++) {
        if (p == uni) continue;
        bool valid = p <= 6 || (p >= 49 && p <= 51);
        int rc = nnp_ft_compile_l2_encap_actions(&a, p, &nh, &need);
        assert(rc == (valid ? 0 : -EINVAL));
        assert(routed(p, true, true) == rc);
        if (valid) assert(nh.dst_hw_port == p && need);
    }
    puts("PASS FTTR UNI 56: unsupported, 255 other ports unchanged and NULL inputs rejected");
}
'''

with tempfile.TemporaryDirectory() as temp:
    path = Path(temp)
    (path / 'test.c').write_text(harness, encoding='utf8')
    subprocess.run([os.getenv('CC', 'cc'), '-std=gnu11', '-O2', '-Wall', '-Wextra',
                    '-Werror', '-ffunction-sections', '-Wl,--gc-sections', '-I', str(src),
                    'test.c', str(src / 'nnp_flow_table.c'), '-o', 'test'], cwd=path, check=True)
    subprocess.run([str(path / 'test')], cwd=path, check=True)
