# Thiết kế: làm rõ ý định lúc thêm feature

Ngày 2026-11-30. Trạng thái: **đã duyệt và implement (2026-11-30); prompt chưa chạy thử với agent thật.**

## Ý định và lý do

Chốt những điều spec chưa nói **trước khi viết code**, tại lúc thêm feature. `/add` đã soạn nháp, hỏi và cho xem examples trước khi approve. Chỗ còn yếu: planner tự nhớ ra điều cần hỏi, và giả định chỉ nằm trong phần tóm tắt của planner.

## Mục tiêu

- Planner rà có hệ thống những chỗ spec để ngỏ.
- Mọi lựa chọn làm đổi hành vi mà người dùng chưa quyết đều được ghi vào feature, hiện ra khi approve, và được coder, tester đọc.

## Không làm

- Không thêm bước, agent hay lần gọi nào vào vòng chạy.
- Không tăng giới hạn hỏi (tối đa 2 vòng, mỗi vòng 3 câu).
- Không đổi initializer (giả định của nó vẫn ở `progress.md` và `GOAL.md`).
- Không phát triển tiếp sprint contract.

**Thất bại nếu:** hỏi nhiều đến mức người dùng bấm cho qua, hoặc danh sách giả định dài và vô nghĩa.

## Các cách đã cân nhắc

| Cách | Được | Mất |
|---|---|---|
| 1. Planner rà theo danh sách cố định | Rẻ nhất, không thêm lần gọi | Tự soát bài mình nên có thể sót |
| 2. Thêm agent phản biện đọc bản nháp | Góc nhìn độc lập | Thêm một lần gọi và thời gian chờ mỗi `/add` |
| 3. Lưu giả định vào feature | Điều không hỏi vẫn lộ ra, kể cả headless và intake | Đổi định dạng feature; dễ bị duyệt cho qua |

**Đã chọn: 1 + 3.** Cách 2 để sau, thêm nếu vẫn sót nhiều.

## Cách làm

### Rà soát (`agents/planner.md`, mở rộng mục 3b)

Sau khi soạn nháp, planner đi qua từng mục áp dụng được cho feature:

1. Đầu vào rỗng, sai hoặc quá giới hạn.
2. Dữ liệu đang có: giữ, đổi hay mất.
3. Thao tác phá huỷ: xác nhận, hoàn tác.
4. Định dạng và thứ tự đầu ra, thông báo lỗi.
5. Giá trị mặc định và giá trị cho phép.
6. Chạy lặp lại hoặc dở dang.
7. Ngoài phạm vi.

Mỗi mục rơi vào đúng một trong ba: **đã có câu trả lời** (yêu cầu, code, quy ước của dự án, `GOAL.md`), **câu hỏi**, hoặc **giả định**. Quy tắc chọn câu hỏi giữ nguyên: tối đa 3 câu quan trọng nhất; phần còn lại và câu trả lời "bạn tự quyết" thành giả định. Điều người dùng đã trả lời đi vào `description`, `steps` hoặc examples, không phải giả định.

### Trường `assumptions`

```json
{"id": "F007", "description": "...", "steps": ["..."],
 "assumptions": ["Text chỉ gồm khoảng trắng bị coi là rỗng"]}
```

- Tùy chọn. Là mảng (được phép rỗng), mỗi phần tử là chuỗi có nội dung. Feature cũ không đổi.
- Chỉ ghi lựa chọn mà người dùng có thể muốn khác (đổi hành vi hoặc phạm vi). Chuyện cách code không ghi. Planner giữ tối đa 8 mỗi feature; nhiều hơn là dấu hiệu cần hỏi hoặc tách. Đây là quy tắc prompt, validator không ép.
- Là một phần của spec: được khoá cùng spec sau approve.
- Sửa qua `amend` (thay cả mảng). Đổi `assumptions` của feature đang `claimed`, `failing` hoặc `passing` đưa nó về `todo`, như khi đổi `description`.

### Theo file

| File | Thay đổi |
|---|---|
| `agents/planner.md` | danh sách rà soát; xuất `assumptions` trong từng feature |
| `scripts/feature-list.sh` | validator kiểm `assumptions` |
| `scripts/backlog.sh` | `amend` nhận `assumptions` và đưa feature về `todo` |
| `commands/add.md`, `commands/backlog.md`, `commands/intake.md` | hiện `assumptions` của từng feature trước khi approve; người dùng sửa được qua "Change something" |
| `agents/coder.md` | làm đúng `assumptions`; thấy sai thì dùng `ask` kèm một đề xuất `amend` (câu trả lời không đổi spec đã khoá), không tự đổi; `/backlog answer` yêu cầu approve đề xuất đó **trước** khi ghi câu trả lời; coder không code khi câu trả lời còn trái giả định đã khoá |
| `agents/tester.md` | hành vi trái một giả định đã khoá là fail |
| `scripts/harness-run.sh` | ghi chú cho planner headless: ghi giả định vào feature |
| `CHANGELOG.md`, `docs/ROADMAP-v5-contract.md` | mô tả; ghi sprint contract là thử nghiệm, mặc định `off` |

`feature-list.sh show` đã in cả feature và khoá spec đã bao gồm mọi trường không phải trạng thái, nên hai chỗ đó không cần đổi.

## Sprint contract hiện có

Giữ nguyên, mặc định `off`, ghi là thử nghiệm. Lỗi "contract đã duyệt không mở lại được" **vẫn còn** với người bật nó. Gỡ hẳn hoặc sửa là việc riêng. Hash spec của contract không gồm `assumptions`, nên đổi giả định không làm contract thành `stale`.

## Kiểm chứng

- `tests/run-tests.sh`: validator nhận và từ chối đúng; `assumptions` đi qua propose, approve; `amend` đặt lại trạng thái; spec lock phát hiện sửa tay.
- Prompt: chạy `/add` thật một lần trên dự án mẫu. Cần bạn cho phép riêng vì tốn phí.
- Đo về sau: sau vài feature, đếm số lần coder phải `ask` hoặc bạn phải sửa một điều lẽ ra nên được hỏi lúc `/add`.

## Để người implement quyết

Câu chữ prompt, cách trình bày danh sách giả định, thứ tự các thay đổi.
