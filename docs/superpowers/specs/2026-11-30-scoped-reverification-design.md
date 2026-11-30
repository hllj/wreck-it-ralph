# Thiết kế: kiểm lại có phạm vi

Ngày 2026-11-30. Trạng thái: **đã duyệt và implement (2026-12-01); chưa đo với agent thật.**

## Ý định và lý do

Khi một feature bị tester đánh fail rồi coder sửa, lần kiểm lại chỉ nên trả lời: lỗi đã báo hết chưa, và bản sửa có làm hỏng gì không. Hiện tester kiểm lại như lần đầu, nên có thể fail tiếp vì một điểm mới, và feature quay vòng.

Số liệu từ hai dự án chạy thật: 13/37 lần fail là fail lần hai trở đi của một feature; ít nhất 8 lần trong đó ghi chú cho thấy lỗi cũ đã sửa hoặc replay đã pass, rồi tester tìm ra điểm khác (đếm theo từ khóa). Gần như không lỗi nào được ghi mức độ.

## Mục tiêu

1. Lần kiểm lại chỉ fail vì lỗi đã báo, hồi quy, hoặc lỗi mới thật sự nghiêm trọng.
2. Mọi phát hiện mới không chặn feature đều thành proposal chờ bạn duyệt, không mất.
3. Mọi lỗi tester báo đều có mức độ và bằng chứng.
4. Quy tắc do script ép, không chỉ nằm trong prompt.

## Không làm

- Không đổi lần kiểm đầu: tester vẫn thăm dò và chấm pass/fail như cũ (chỉ đổi cách ghi lỗi).
- Không đổi model, effort, replay, sprint contract, coverage, leo thang, số lần fail trước khi hỏi người.

**Thất bại nếu:** lỗi `blocker` tìm thấy muộn vẫn pass; lỗi đã báo chưa sửa vẫn pass; phát hiện bị hoãn biến mất.

## Ràng buộc

`bash` 3.2, `git`, `jq`; không thêm phụ thuộc; kiểm thử hiện có vẫn pass (trừ chỗ gọi `fail` không kèm findings, sửa theo quy tắc mới); harness cũ chạy sau `setup --refresh`.

## Các cách đã cân nhắc

| Cách | Được | Mất | |
|---|---|---|---|
| **A. Kiểm lại có phạm vi** | Cắt vòng lặp, giữ nguyên độ kỹ lần đầu, tạo dữ liệu mức độ lỗi. Ước tính thô 5–10% | Lỗi vừa phải tìm muộn không còn chặn feature | **Bạn chọn** |
| B. Profile theo rủi ro | Có thể tới khoảng 18% | Chưa đoán được rủi ro; đo tốn tiền | |
| C. Giảm effort tester | Ít code nhất | Chưa biết tiết kiệm và bỏ sót bao nhiêu | |

## Mức độ lỗi

| Mức | Nghĩa |
|---|---|
| `blocker` | Mất hoặc hỏng dữ liệu; lộ secret hay lỗ hổng bảo mật; crash; hành vi chính trong `description` không dùng được; trái một assumption đã khóa |
| `major` | Một lời hứa trong `description` sai ở trường hợp không chính |
| `minor` | Câu chữ, hình thức, bất tiện không sai kết quả |

## Thế nào là một lần kiểm lại

`report.sh` ghi `.harness/evidence/<ID>/open-findings.json` mỗi khi fail: các lỗi đang mở (đánh số `D1`, `D2`…) và hash phần spec của feature. `pass` xóa file; `blocked` và `inconclusive` giữ nguyên.

Một feature được kiểm lại có phạm vi khi **đủ cả ba**:

- có file đó,
- hash spec còn khớp,
- feature đã fail ít nhất một lần kể từ lần bạn trả lời hoặc lần pass gần nhất.

Thiếu một điều thì kiểm đầy đủ. Vì vậy fail do verify gate (tester chưa từng kiểm), spec đã sửa, bạn vừa trả lời câu hỏi, hay mất evidence đều về kiểm đầy đủ.

## Lần kiểm lại làm gì

Lệnh lấy task của tester nói rõ feature nào đang kiểm lại và liệt kê lỗi mở. Tester:

- **Vẫn làm:** chạy app, replay mọi example, kiểm mọi tiêu chí contract, kiểm hồi quy 1–2 feature liên quan, phân loại coverage gap chưa phân loại.
- **Thêm:** kiểm từng lỗi mở và báo `--prior <file.json>`: `[{"id":"D1","status":"fixed|still_broken|not_run","observed":"..."}]`.
- **Bỏ:** vòng thăm dò mới ngoài các lỗi đã báo. Có thể thử đầu vào sát lỗi cũ để chắc bản sửa không chỉ khớp đúng một trường hợp. Phát hiện tình cờ vẫn ghi vào findings.

## Script ép gì

| Verdict khi kiểm lại | Điều kiện |
|---|---|
| `pass` | Như hiện nay, **và** mọi lỗi mở là `fixed` kèm `observed`, **và** không có finding mới nào là `blocker` hay hồi quy `blocker`/`major` |
| `fail` | Có ít nhất một: example fail; tiêu chí contract fail; lỗi mở `still_broken`; finding mới `blocker`; finding `kind: regression` mức `blocker`/`major` |
| `fail` không đủ điều kiện | Bị từ chối, kèm hướng dẫn: báo `pass` và đưa phát hiện vào `--findings` |

Finding mới không chặn (ở cả `pass` lẫn `fail`) được script gom thành **một proposal** (`by: tester`, mỗi finding một feature mới, ghi rõ input, expected, observed và feature gốc). Nó chờ `/wreck-it-ralph:backlog` như mọi proposal. Nếu file proposal lỗi, verdict vẫn áp dụng, có cảnh báo, và finding vẫn nằm trong `report.json`.

Lỗi mở mới sau một lần fail khi kiểm lại: lỗi `still_broken` cũ cộng finding mới thuộc loại chặn.

## Đổi ở mọi lần kiểm

- Mỗi finding phải có `severity` hợp lệ và `observed` không rỗng.
- `fail` phải kèm ít nhất một lỗi đã ghi: example fail, tiêu chí contract fail, hoặc finding. Ghi chú suông bị từ chối. Áp dụng cả cho fail hồi quy ở feature khác.

## Tắt được

`.harness/config.json`: `"tester": {"recheck": "scoped"}` là mặc định (kể cả khi thiếu khóa); `"full"` giữ cách cũ cho lần kiểm lại. Quy tắc ghi findings vẫn áp dụng.

## File đụng tới

`scripts/harness-report.sh`, `scripts/harness-step.sh` (`cmd_task`), `agents/tester.md`, kiểm thử, `docs/reference.md` và bản tiếng Việt, `commands/help.md`, `CHANGELOG.md`, ghi chú mục tương ứng trong `docs/ROADMAP-v5-contract.md`.

## Kiểm chứng

- Kiểm thử script cho từng dòng trong hai bảng trên, cho ba điều kiện kiểm lại, và cho `recheck: full`.
- Chưa chứng minh được bằng kiểm thử script: tester thật có thu hẹp việc kiểm và tốn ít hơn không. Muốn đo phải chạy agent thật với một lỗi cài sẵn (tốn tiền, sẽ hỏi bạn trước). Không chạy thì theo dõi trên dự án thật: số lần fail mỗi feature và chi phí tester mỗi feature pass.
- Mức tiết kiệm 5–10% là ước tính, chưa đo.

## Tôi tự quyết, bạn xem lại

- Bật mặc định cho harness đã có.
- Hồi quy mức `minor` không chặn.
- Lần fail đầu có cả lỗi `minor` thì lần kiểm lại vẫn đòi sửa chúng, vì chúng đã được giao cho coder.
- Một proposal cho mỗi verdict, không phải mỗi finding.
- Thêm khi lập kế hoạch: hash của `open-findings.json` được ghi vào lịch sử attempt của feature. File bị sửa tay thì không khớp và feature được kiểm đầy đủ.

## Để người làm tự quyết

Định dạng `open-findings.json`, câu chữ task, prompt và thông báo lỗi, cách xếp kiểm thử.
