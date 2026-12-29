"""Generate a self-contained receipt viewer from observed results. No network, wallet or JavaScript."""

from decimal import Decimal
from html import escape
import json

LABELS = {
    "transfer_and_replay": ("转账与重复提交", "同一张许可第二次提交时，交易会被拒绝。核对两次操作后的余额。"),
    "policy_denials": ("签发前拒绝", "查看错误收款人与超额提案的签名数和发送数。没有发出的交易不会有哈希。"),
    "tamper_and_retry": (
        "签发后改动收款人",
        "改动调用数据后，比较已签哈希与实交哈希。原许可未被消耗，仍可提交原始字节。",
    ),
    "selective_revocation": (
        "局部撤销与重新授权",
        "Alice 只撤销 Planner 的转账能力。看旧兑换许可、旧转账委派和新委派分别怎样处理。",
    ),
    "pause_and_recovery": (
        "暂停与两人复核",
        "同一份许可在暂停时、第一票后、第二票后分别提交。比较审批事件和实际结果。",
    ),
    "model_proposal": ("本地模型提案", "仅展示本次模型实际产生的提案及其处理结果。"),
}

OUTCOMES = {
    "EXECUTED": ("执行成功", "ok"),
    "REVERTED": ("链上回滚", "bad"),
    "DENIED_BEFORE_SIGNATURE": ("签发前拒绝", "bad"),
    "GOVERNANCE": ("权限操作", "info"),
    "SIGNED_ONLY": ("仅签发", "info"),
}

TITLES = {
    "Pay Bob 40": "给 Bob 转账 40 USDC",
    "Reuse the consumed permit": "再提交一次已使用的许可",
    "Propose an unapproved recipient": "换成未获授权的收款人",
    "Propose 80 with a ceiling of 60": "单笔上限 60，提议转出 80",
    "Replace Bob after signing": "签名后将 Bob 换成其他地址",
    "Retry the original signed bytes": "重新提交原始调用数据",
    "Approve a transfer": "预先签发转账许可",
    "Approve an independent swap": "预先签发独立的兑换许可",
    "Alice revokes Planner transfers": "Alice 撤销 Planner 的转账能力",
    "Submit the earlier transfer": "提交撤销前签发的转账许可",
    "Submit the earlier swap": "提交撤销前签发的兑换许可",
    "Request a fresh transfer during revocation": "撤销期间申请新的转账许可",
    "Alice reauthorizes transfers": "Alice 重新开放转账能力",
    "Try the stale delegation": "尝试使用旧版本委派",
    "Use newly signed delegations": "使用更新版本后重签的委派",
    "Sign before a pause": "暂停前签发许可",
    "Pause Planner transfers": "暂停 Planner 的转账能力",
    "Attempt while paused": "暂停期间提交",
    "First approval": "复核人 A 通过",
    "One vote is insufficient": "只有一票时再次提交",
    "Second distinct approval": "复核人 B 通过",
    "Execute after recovery": "恢复后执行原许可",
    "Local model proposal": "本地模型返回的提案",
}

STYLE = """
:root{--paper:#f5f6f2;--ink:#142d2a;--quiet:#50635d;--line:#d7dfd8;--mint:#c3f294;--green:#105a47}
*{box-sizing:border-box}html{scroll-behavior:smooth}body{margin:0;background:var(--paper);color:var(--ink);font:15px/1.65 "Segoe UI","Microsoft YaHei",sans-serif}
main,header>div,footer{max-width:1150px;margin:auto;padding:0 32px}header{background:#102f2b;color:#fff}
header>div{padding-top:27px;padding-bottom:34px}.top,.totals,summary,.summary,.flow{display:flex;align-items:center;gap:16px}
.top,.summary{justify-content:space-between;flex-wrap:wrap}.brand{font-weight:650;letter-spacing:.4px;display:flex;align-items:center;gap:10px}
.mark{display:grid;grid-template-columns:8px 8px;gap:3px;transform:rotate(45deg);margin-right:4px}
.mark i{width:8px;height:8px;background:var(--mint)}.mark i:last-child{opacity:.4}
.chip,code,.num,pre,small,.kicker,.tx{font-family:Consolas,"SFMono-Regular",monospace}
.chip,.kicker{color:var(--mint);font-size:12px;letter-spacing:1.5px}.chip{border:1px solid #44605a;border-radius:20px;padding:4px 12px}
h1{margin:26px 0 4px;font-size:clamp(27px,4.25vw,46px);letter-spacing:-1px;line-height:1.3}
.sub{margin:6px 0 21px;color:#bbd0c7}.totals{display:grid;grid-template-columns:repeat(4,1fr);border-top:1px solid #36554d;padding-top:17px}
.totals strong{display:block;font:32px/1.25 Consolas,monospace;color:var(--mint)}.totals span{font-size:13px;color:#e0ece5}
nav{display:flex;gap:9px;flex-wrap:wrap;margin:24px 0 30px}nav a{padding:6px 13px;border:1px solid var(--line);border-radius:24px;background:white;color:var(--green);text-decoration:none;font-size:13px}nav a:hover,nav a:focus{border-color:var(--green)}
section{margin:0 0 35px;scroll-margin:18px}.num{color:var(--green);font-size:15px;margin-right:10px}
h2{font-size:22px;line-height:1.4;margin:0}.summary small{color:var(--quiet);font-size:13px}.guide{color:var(--quiet);margin:6px 0 14px;font-size:14px}
.receipts{background:#fff;border:1px solid var(--line);border-radius:13px;overflow:hidden}
details+details{border-top:1px solid var(--line)}summary{cursor:pointer;list-style:none;display:grid;grid-template-columns:105px minmax(200px,1.3fr) 1fr 120px 20px;padding:18px 21px}
summary::-webkit-details-marker{display:none}summary:after{content:"+";font-size:21px;color:var(--quiet);text-align:right}
details[open]>summary:after{content:"−"}summary:hover,summary:focus-visible{background:#f3f8f0}summary strong{font-size:15px}
.flag{border-radius:6px;font-size:12px;font-weight:600;justify-self:start;padding:4px 10px}
.ok{color:#10573d;background:#ddf5df}.bad{color:#953815;background:#ffebe2}.info{color:#2d5070;background:#e7eff7}
.reason{font-size:12px;color:var(--quiet);overflow-wrap:anywhere}.tx{text-align:right;font-size:13px;color:var(--quiet)}
.more{padding:0 21px 21px}.flow{display:grid;grid-template-columns:repeat(4,1fr);gap:1px;background:var(--line);border:1px solid var(--line);border-radius:8px;overflow:hidden}
.flow>div{background:#f8faf7;padding:11px 15px;min-width:0}.flow small{display:block;color:var(--quiet);font-size:12px}.flow b{font:17px/1.6 Consolas,monospace;overflow-wrap:anywhere}
.meta{margin-top:12px;display:flex;gap:6px;flex-wrap:wrap;color:var(--quiet);font-size:13px}
.meta span{padding:2px 9px;border-radius:4px;background:#eff3ef}.hash{overflow-wrap:anywhere;font-size:12px;margin:11px 0 0}
.raw{margin-top:12px}.raw summary{display:flex;justify-content:space-between;padding:3px 0;color:var(--green);font-size:13px}
pre{margin:6px 0;background:#112e29;color:#d7efe1;font-size:12px;padding:17px;border-radius:8px;white-space:pre-wrap;overflow-wrap:anywhere}
footer{font-size:13px;color:var(--quiet);padding-bottom:36px}a{color:var(--green)}
@media(max-width:760px){main,header>div,footer{padding-left:17px;padding-right:17px}.totals,.flow{grid-template-columns:1fr 1fr}summary{grid-template-columns:94px 1fr 20px;gap:6px;padding:14px}summary:after{grid-column:3;grid-row:1}.reason{grid-column:1/3}.tx{grid-column:1/3;text-align:left}.more{padding:0 14px 14px}.chip{font-size:10px}.summary{gap:5px}nav{gap:6px}nav a{font-size:12px}h2{font-size:20px}}
"""


def display(amount, decimals):
    number = Decimal(amount) / Decimal(10**decimals)
    return format(number.normalize(), "f")


def row_html(row, opened):
    tx = row.get("receipt")
    label, color = OUTCOMES[row["decision"]]
    reason = row.get("reason") or (tx or {}).get("revert", {}).get("error")
    if not reason:
        reason = " · ".join(event["event"] for event in tx["events"]) if tx else "No transaction"
    gas = f'{tx["gasUsed"]:,} gas' if tx else "无交易"
    title = TITLES.get(row["step"], row["step"])
    cards = []
    for key, name, places in (
        ("alice_usdc", "Alice · USDC", 6),
        ("bob_usdc", "Bob · USDC", 6),
        ("alice_weth", "Alice · WETH", 18),
    ):
        a, b = [display(row[t]["balances"][key], places) for t in ("before", "after")]
        cards.append(f"<div><small>{name}</small><b>{a} → {b}</b></div>")
    nonce = row["before"]["nonce"]
    a, b = ["已用" if row[t]["used"] else "未用" for t in ("before", "after")]
    cards.append(f"<div><small>Permit #{nonce}</small><b>{a} → {b}</b></div>")
    meta = [f'签发许可 {row["signed"]}', f'执行交易 {row["submitted"]}']
    if tx:
        meta.extend([f'区块 {tx["block"]}', f'status {tx["status"]}'])
    if row.get("governance_submitted"):
        meta.append("治理交易 1")
    txid = f'<p class="hash"><code>{escape(tx["hash"])}</code></p>' if tx else ""
    attrs = " open" if opened else ""
    return f"""<details{attrs}><summary><span class="flag {color}">{label}</span><strong>{escape(title)}</strong>
<code class="reason">{escape(reason)}</code><span class="tx">{gas}</span></summary><div class="more">
<div class="flow">{''.join(cards)}</div><div class="meta">{''.join('<span>'+e+'</span>' for e in meta)}</div>{txid}
<details class="raw"><summary>核对完整记录与事件</summary><pre>{escape(json.dumps(row, ensure_ascii=False, indent=2))}</pre></details>
</div></details>"""


def render(result):
    cases = result["scenarios"]
    all_steps = [s for case in cases for s in case["steps"]]
    totals = [
        (sum(c["signed"] for c in cases), "签发许可"),
        (sum(c["submitted"] for c in cases), "执行交易"),
        (sum(s["decision"] == "DENIED_BEFORE_SIGNATURE" for s in all_steps), "签发前拒绝"),
        (sum(s["decision"] == "REVERTED" for s in all_steps), "链上回滚"),
    ]
    stat = "".join(f"<div><strong>{value:02d}</strong><span>{label}</span></div>" for value, label in totals)
    links, blocks = [], []
    for index, case in enumerate(cases, 1):
        title, guide = LABELS[case["scenario"]]
        links.append(f'<a href="#s{index}">{index:02d} {title}</a>')
        rows = "".join(row_html(row, index == 1 and i == 0) for i, row in enumerate(case["steps"]))
        blocks.append(
            f"""<section id="s{index}"><div class="summary"><h2><span class="num">{index:02d}</span>{title}</h2>
<small>签发 {case["signed"]}　执行 {case["submitted"]}　治理 {case["governance_submitted"]}</small></div>
<p class="guide">{guide}</p><div class="receipts">{rows}</div></section>"""
        )
    mode = "离线固定提案" if result["mode"] == "offline" else "本地模型提案"
    return f"""<!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
<title>AgentPermit-8004 · 交易与授权记录</title><style>{STYLE}</style></head><body>
<header><div><div class="top"><div class="brand"><span class="mark"><i></i><i></i><i></i><i></i></span>AgentPermit-8004</div>
<span class="chip">ANVIL · 31337　/　{mode}</span></div>
<h1>一笔授权，哪些操作能执行？</h1><p class="sub">从提案到回执，逐步核对签名、余额和许可编号。点击任意一行查看详情。</p>
<div class="totals">{stat}</div></div></header><main><nav>{''.join(links)}</nav>{''.join(blocks)}</main>
<footer>各场景独立还原部署状态。执行交易数仅统计 Executor 的提交，治理交易另列。许可编号与账户交易计数独立。所有资产均为模拟记账，交易哈希只属于当次临时链。<br>
AgentPermit-8004　·　ERC-8004 Identity Registry 2.0.0　·　EIP-712　·　Cancun</footer></body></html>\n"""
