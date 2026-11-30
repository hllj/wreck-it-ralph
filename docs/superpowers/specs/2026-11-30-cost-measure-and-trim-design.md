# Thiết kế: đo đúng chi phí và cắt phần lãng phí

Ngày 2026-11-30. Trạng thái: **đã duyệt và implement (2026-11-30); đo một lần mỗi bên trên backlog CLI nhỏ (xem CHANGELOG: 1,58 → 0,80 USD); preset `web` và headless chưa thử với agent thật.**

## Ý định và lý do

Giảm chi phí mỗi feature pass mà **không đổi model, không đổi cách tester chấm**, và có số đo đủ tin để sau này quyết hướng "profile theo rủi ro".

Số liệu từ hai dự án chạy thật bằng `/run` (transcript cục bộ, quy đổi theo giá API niêm yết, ước tính khoảng 251 USD; transcript của một dự án thiếu một phần):

| Quan sát | Số đo |
|---|---|
| Sổ chi phí do LLM điều phối ghi | Một dự án: 22/55 dòng token tròn nghìn, 23 dòng thiếu thời gian; 15 dòng tester so với 38 transcript tester |
| Cache read không tính vào `TOKENS` | Khoảng 40% chi phí |
| Ngữ cảnh request đầu | Coder, tester khoảng 60k token; planner (chỉ `Read, Grep, Glob`) 7k |
| Đính kèm planner không có mà coder, tester có | Danh sách skill khoảng 36k ký tự, danh sách tool hoãn nạp khoảng 25k ký tự |
| `progress.md` trong kết quả tool của coder, tester | 18–38% số ký tự |
| Phiên điều phối | 15% chi phí; một phiên 661 request cho khoảng 62 session |
| Curator (`every: 10`) | Một dự án 40 session không lần nào thành công |

## Mục tiêu

1. Mọi lần gọi agent được ghi sổ bằng code, đủ bốn loại token, không phụ thuộc LLM.
2. Coder, tester, curator, initializer chỉ nạp tool chúng cần.
3. Agent đọc phần liên quan của nhật ký, không đọc cả file.
4. Mỗi bước pipeline tốn của phiên điều phối 2 lần gọi tool (lấy bước, chạy agent), kể cả việc mở và đóng session.

## Không làm

- Không đổi model, effort, leo thang, tiêu chí pass/fail của tester.
- Không có profile theo rủi ro, làn nhanh, hay thay đổi sprint contract.
- Không đổi nghĩa của `max_tokens` (vẫn không tính cache read), để cap đang đặt không đột nhiên nổ sớm.

**Thất bại nếu:** sổ vẫn thiếu hoặc đếm hai lần; coder hay tester không làm được việc vì thiếu tool; tỷ lệ pass hoặc chất lượng verdict tệ đi.

## Ràng buộc

`bash` 3.2, `git`, `jq`; macOS và Linux. Không thêm phụ thuộc. 675 kiểm thử hiện có vẫn pass. Harness đã cài từ bản cũ vẫn chạy sau `setup --refresh`.

## Các cách đã cân nhắc

Hướng chung (người dùng chọn cách 1 trong ba): **1. đo đúng và lấy phần lợi sẵn**; 2. profile theo rủi ro (tiết kiệm lớn hơn, đánh đổi chất lượng, cần số đo trước); 3. headless làm mặc định (ít code nhất, mất trải nghiệm tương tác).

Cách ghi sổ:

| Cách | Được | Mất |
|---|---|---|
| A. Siết prompt orchestrator | Ít code | Vẫn dựa vào LLM, vẫn không có cache read |
| B. Hook `SubagentStop` đọc transcript ngay | Đơn giản | Tài liệu nói transcript ghi bất đồng bộ, có thể thiếu lượt cuối |
| C. Hook chỉ ghi con trỏ, gate đọc transcript sau | Không lo ghi trễ, logic nằm trong gate | Thêm một bước "thu sổ" |

**Đề xuất và dùng trong thiết kế này: C.**

## Phần 1: sổ chi phí tự động

**Hook** (`hooks/usage-hook.sh`, sự kiện `SubagentStop`):

- Thoát ngay, exit 0, nếu thư mục làm việc không có `.harness/`, hoặc có biến `HARNESS_HEADLESS` (runner headless đặt; chi phí đã có trong JSON của CLI, tránh đếm đôi).
- Ghi một dòng vào `.harness/usage-queue.jsonl` (gitignore): `agent_id`, `agent_type`, `agent_transcript_path`, `transcript_path`, `run`, `session`, `step`.
- Chỉ nhận agent `wreck-it-ralph:*`, cộng thêm mọi subagent khi một session đang mở (bước extension chạy bằng `general-purpose`). Ngoài loop (planner của `/add`) ghi `run: 0`.
- Không bao giờ làm hỏng phiên: mọi lỗi đều exit 0 và ghi cảnh báo ra stderr.

**Thu sổ** (`step.sh ledger collect`), được gọi đầu các lệnh `begin`, `next`, `end`, `ledger`, `budget`:

- Đọc transcript, gộp theo `requestId` (mỗi request có nhiều dòng; lấy giá trị lớn nhất mỗi trường), bỏ model `<synthetic>`.
- Ghi `input`, `output`, `cache_creation` (tách 5 phút và 1 giờ), `cache_read`, số request, thời gian, model, `agent_id`, `source: "transcript"`.
- Mỗi `agent_id` một dòng: thu lại (agent được gọi tiếp) thì thay dòng cũ.
- Transcript chưa đọc được: giữ trong hàng đợi, thử lại lần sau. `end` cảnh báo nếu bước đã chạy mà không có số.
- Chỉ đọc số và tên model, không chép nội dung hội thoại.

**Chi phí ước tính:** bảng giá `scripts/prices.json` (có ngày cập nhật, ghi đè được bằng `config.pricing`). Mỗi dòng có `cost_usd` và `cost_estimated: true`; model lạ thì không có cost và báo cáo nói rõ. Giá lấy theo tài liệu API; giá cache read của Haiku phải kiểm lại khi implement.

**Phiên điều phối:** cũng đọc `transcript_path`, cộng các request từ lúc bắt đầu run, ghi `agent: "orchestrator"`. Chỉ để báo cáo (có thể lẫn chat khác), **không tính vào cap**.

**Hệ quả hành vi:** `budget.max_cost_usd` bắt đầu có tác dụng trong `/run`, theo giá ước tính. `commands/run.md` bỏ bước tự ghi `ledger add`; lệnh đó vẫn còn cho extension và headless.

## Phần 2: giới hạn tool

Thêm `tools:` vào frontmatter (giữ `disallowedTools`):

| Agent | `tools` |
|---|---|
| coder, initializer | `Bash, Read, Edit, Write, NotebookEdit, Glob, Grep, WebFetch, WebSearch, Monitor, TaskStop, mcp__playwright__*` |
| tester | `Bash, Read, Edit, Write, Glob, Grep, Monitor, TaskStop, mcp__playwright__*` |
| curator | `Bash, Read, Edit, Write, Glob, Grep` |

- Không có `Skill`, `ToolSearch`, `Agent`.
- **Đánh đổi:** coder, tester không còn dùng được MCP khác và skill của người dùng. Lối thoát sẵn có: chép agent vào `.harness/agents/<role>.md`, harness sẽ chạy nó bằng `general-purpose` với đủ tool.
- Preset `web`: chỉ khớp MCP server tên `playwright`. `doctor` cảnh báo nếu preset là `web` mà không thấy server tên đó.
- Headless: với bốn vai có sẵn (không áp cho bước extension) thêm `--tools <danh sách built-in>`, `--disable-slash-commands`, và `--strict-mcp-config` khi có file MCP. Dò hỗ trợ cờ qua `claude --help` như `--max-budget-usd`.
- Cần xác nhận bằng chạy thật: `mcp__playwright__*` được chấp nhận trong agent của plugin, và agent không lỗi khi server vắng mặt. Tài liệu ghi cú pháp này nhưng không nói rõ riêng cho plugin.

## Phần 3: nhật ký gọn và curator chạy thật

- `step.sh progress [<ID>]`: 3 mục mới nhất, thêm tối đa 2 mục gần nhất nhắc tới `<ID>`, trần 8KB (cắt có ghi chú, kèm đường dẫn file đầy đủ).
- Prompt coder, tester dùng lệnh này thay cho đọc cả `progress.md`; vẫn được `grep` khi cần. Curator và planner giữ như cũ.
- Ngưỡng xoay vòng `progress_max_kb` giữ nguyên: giới hạn đọc đã do lệnh trên đảm nhận.
- `every: N` đổi từ "số session chia hết cho N" thành "đã N session kể từ lần bước đó chạy thành công", nên bị lỡ thì chạy bù.
- `run.md` ghi rõ: tester trả verdict FAIL là bước **chạy thành công** (`ok`); `failed` chỉ khi agent lỗi hoặc không làm xong. Hiện cách hiểu không nhất quán và có thể làm bỏ các bước sau.

## Phần 4: gộp lệnh điều phối

`step.sh next [--new-run] [--prev ok|failed]` (ghi chú của bước trước qua stdin):

- Ghi note bước trước và thu sổ.
- Chưa có session thì tự `begin`; hết bước (hoặc bước `blocking` trước đó `failed`) thì tự `end`, in kết quả, rồi `begin` session kế trong cùng lần gọi.
- Tự bỏ qua bước `SKIP`, tự chạy bước `cmd:`, xử lý bước contract và hết giờ.
- In `ACTION=agent|stop`. Với `agent`: `STEP`, `TYPE`, `MODEL`, rồi `---TASK---` và nội dung task (kèm `---PROMPT---` khi `general-purpose`). Với `stop`: `REASON`, `CODE`.
- `commands/run.md` rút còn: `next --new-run`, rồi lặp Agent và `next` đến khi `stop`, rồi `summary`.
- Các lệnh `begin`, `end`, `task`, `spawn-info`, `plan`, `note` giữ nguyên và `next` dùng lại chúng; runner headless chưa đổi sang `next`.

Kèm theo: sửa `harness-run.sh` để coder song song được ghi model và cờ escalated.

## Thứ tự và cách đo

1. Phần 1 trước. Chạy một backlog nhỏ cố định để lấy số nền.
2. Phần 2, 3, 4, mỗi phần một commit kèm kiểm thử script.
3. Chạy lại cùng backlog, so bằng `ledger report`.

Hai lần chạy thật tốn tiền (ước chừng dưới 10 USD cả hai). **Hỏi người dùng trước khi chạy.** Mỗi bên một, hai lần chạy chỉ cho thấy chênh lệch lớn, không đủ để kết luận về chất lượng.

| Tiêu chí | Đạt khi |
|---|---|
| Sổ | Tổng token khớp transcript trên fixture; chạy thật không thiếu agent nào |
| Ngữ cảnh đầu của coder, tester | Từ khoảng 60k xuống dưới 25k (mục tiêu, chưa đo được trước) |
| Phiên điều phối | Không quá 5 request mỗi session coder và tester (hiện trung bình khoảng 11) |
| Đọc nhật ký | Không quá 8KB mỗi lần gọi agent qua lệnh mới |
| Chất lượng | Backlog đo pass như trước |

Kỳ vọng tiết kiệm tổng khoảng 15–30%. Đây là ước tính, chưa đo.

## Để người làm tự quyết

Tên hàm và cách chia file trong `scripts/`, định dạng hàng đợi, cách xếp kiểm thử mới, câu chữ prompt và tài liệu (`docs/reference.md`, bản tiếng Việt, `CHANGELOG.md`).
