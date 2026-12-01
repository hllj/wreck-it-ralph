# Thiết kế: coder tự thử trước khi claim

Ngày 2026-12-01. Trạng thái: **đã duyệt và implement (2026-12-01); chưa đo với agent thật.**

## Ý định và lý do

Giảm số feature bị tester đánh fail ngay lần đầu, để bớt vòng coder và tester. Không đổi cách tester chấm.

Đọc ghi chú fail đầu tiên của 24 feature từng fail ở hai dự án thật (`rag-ops`, `rag-ops-v2`; một người đọc và phân loại):

| Dạng lỗi chính | Số feature | Ví dụ |
|---|---|---|
| Hỏng giữa chừng hoặc dịch vụ phụ lỗi: mất dữ liệu, treo, chạy lại không hội tụ | 8 | tracker chết làm ingest treo 21 phút |
| Đầu vào hoặc file hỏng: traceback, sai exit code | 6 | JSON lồng sâu gây `RecursionError` |
| Môi trường thật khác test | 5 | chỉ pass nhờ `.env` của máy dev; mock che thư viện thật |
| Dữ liệu hợp lệ nhưng khác thường | 3 | file rỗng lọt qua chốt chống xóa |
| Khác | 2 | verify command bắt nhầm `.pyc` |

Prompt coder đã yêu cầu "try a few inputs beyond the steps" từ bản đầu, kể cả khi hai dự án này chạy. Câu chung chung chưa đủ.

## Mục tiêu

1. Trước lần claim đầu, coder phải thử bốn dạng lỗi trên và ghi lại đã chạy gì, thấy gì.
2. `claim` bị từ chối nếu thiếu bản ghi.
3. Tắt được.

## Không làm

- Không đổi tester, tiêu chí pass/fail, replay, contract, model, effort, leo thang.
- Không đưa bản ghi cho tester (tránh tester bỏ qua những gì coder nói đã thử).
- Không thêm agent hay bước pipeline.

**Thất bại nếu:** coder điền cho có và tỷ lệ fail lần đầu không giảm trong khi chi phí coder tăng; feature không liên quan (chỉ sửa tài liệu) bị kẹt không claim được.

## Ràng buộc

`bash` 3.2, `git`, `jq`; không thêm phụ thuộc; kiểm thử hiện có vẫn pass (trừ chỗ phải thêm bản ghi hoặc tắt tính năng); harness cũ chạy sau `setup --refresh`.

## Các cách đã cân nhắc

| Cách | Được | Mất | |
|---|---|---|---|
| Chỉ viết rõ hơn trong prompt coder | Ít code nhất | Không biết coder có làm; câu tương tự đã không đủ | Loại |
| **Bản ghi do script đòi khi `claim`** | Việc thử bắt buộc phải để lại dấu vết | Script không kiểm được thử có thật hay kỹ | **Đề xuất** |
| Thêm một agent tự thử giữa coder và tester | Con mắt thứ hai | Thêm một lần gọi agent mỗi feature, ngược mục tiêu giảm chi phí | Loại |

Hướng chung đã chọn: A (giảm fail lần đầu), thay vì effort tester theo rủi ro hoặc leo thang chậm hơn.

## Bốn dạng phải thử

| Khóa | Coder phải trả lời |
|---|---|
| `bad_input` | Đầu vào, config, file dữ liệu hỏng, rỗng, quá lớn hay lồng sâu: có báo lỗi đúng như spec, không traceback? |
| `failure_midway` | Dịch vụ phụ chết hoặc chậm, chỗ ghi không ghi được, bị ngắt giữa hai lần ghi, rồi chạy lại: có mất dữ liệu, treo, hay không hội tụ? |
| `edge_data` | Giá trị hợp lệ nhưng khác thường (rỗng, xuống dòng, unicode, giống thứ đang bị chặn): chốt chặn có lọt hoặc chặn nhầm? |
| `real_environment` | Chạy qua đúng cửa vào người dùng dùng, `HOME` tạm, không `.env` của dev, tiến trình riêng, trạng thái cũ còn sót, thư viện thật thay vì mock: còn đúng không? |

Lỗi tìm thấy mà trái `description` thì phải sửa trước khi claim (quy tắc đã có).

## Hành vi

Coder nộp: `.harness/feature-list.sh probe <ID> --file <p.json>`

```json
[{"check": "bad_input", "status": "ran", "did": "lệnh hoặc thao tác", "observed": "thấy gì"},
 {"check": "failure_midway", "status": "not_applicable", "why": "chỉ sửa tài liệu"}]
```

Script nhận khi: đủ cả bốn khóa, mỗi khóa một lần; `ran` có `did` và `observed` không rỗng; `not_applicable` có `why` không rỗng. Cả bốn đều `not_applicable` vẫn được nhận. Bản ghi lưu ở `.harness/evidence/<ID>/self-probe.json`, và lịch sử attempt có sự kiện `probe` kèm hash phần spec.

`claim` đòi một sự kiện `probe` khớp spec hiện tại. Đã có rồi thì lần sửa sau khi fail không phải làm lại. Spec đổi thì làm lại. Thiếu thì thông báo lỗi nói cách nộp.

Task của coder nhắc việc này khi feature đích chưa có bản ghi.

## Tắt được

`.harness/config.json`: `"coder": {"self_probe": "required"}` là mặc định (kể cả khi thiếu khóa); `"off"` bỏ yêu cầu. Giá trị lạ: cảnh báo và coi là `required`.

## File đụng tới

`scripts/feature-list.sh`, `scripts/harness-step.sh` (`cmd_task`), `agents/coder.md`, `templates/config.json`, kiểm thử, `docs/reference.md` và bản tiếng Việt, `commands/help.md`, `skills/loop-design/SKILL.md`, `CHANGELOG.md`.

## Kiểm chứng

- Kiểm thử script cho quy tắc nhận bản ghi, chốt ở `claim`, spec đổi, và khi tắt.
- Script **không** chứng minh được coder thử thật hay tỷ lệ fail giảm. Bốn dạng được rút ra từ chính 24 lỗi này, cùng một loại dự án, nên con số bao phủ lạc quan hơn thực tế.
- Muốn biết có lợi không: trên dự án thật, so số feature fail lần đầu và chi phí coder mỗi feature pass. Mức tiết kiệm 5–15% là ước tính, chưa đo.

## Tôi tự quyết, bạn xem lại

- **Bật mặc định**, kể cả harness đã cài. Mỗi feature coder tốn thêm token dù chưa chứng minh được lợi.
- Chỉ đòi trước lần claim đầu của một spec; lần sửa sau khi fail đã có kiểm lại có phạm vi.
- Không ép phải có ít nhất một `ran`, để feature thuần tài liệu không phải bịa.
- Không cho tester xem bản ghi.

- Thêm khi lập kế hoạch: sửa lỗi có sẵn ở chế độ coder song song (đã tái hiện): bước gộp claim lại ở cây chính nhưng bỏ mất bản ghi RED của worker, nên feature có example làm lệnh gộp dừng với lỗi. Bản ghi tự thử cần cùng đường đó.

## Để người làm tự quyết

Câu chữ task, prompt và thông báo lỗi, giới hạn độ dài trường, cách xếp kiểm thử.
