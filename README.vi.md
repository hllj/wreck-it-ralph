# wreck-it-ralph

[English](README.md) · **Tiếng Việt**

Plugin Claude Code xây phần mềm **từng feature một, qua bao nhiêu session cũng được**. Mỗi agent bắt đầu với context mới, kế hoạch và bằng chứng nằm trên đĩa và trong git, và script (không phải model) quyết định thế nào là xong.

> **Trạng thái: 0.0.10, bản pre-release.** Đã kiểm bằng bộ test của chính nó và vài lần chạy end-to-end nhỏ với agent thật. Đọc [Giới hạn đã biết](#giới-hạn-đã-biết) trước khi dựa vào nó.
>
> Đây là bản dịch của `README.md`. Nếu hai bản khác nhau, bản tiếng Anh là chuẩn.

## Cách hoạt động

```
bạn: /init, /add               vòng lặp, mỗi session một feature
      │                        ┌────────────────────────────────────────────┐
      ▼                        │ coder ─▶ verify gate ─▶ tester ─▶ end gate │
 danh sách feature đã khoá ──▶ │ viết     chạy lệnh      chấm      cây git  │
 (examples, assumptions)       │ code     test của bạn             sạch     │
                               └────────────────────────────────────────────┘
```

- **Bạn quyết định làm gì.** Agent chỉ đề xuất feature; không gì vào spec đã khoá khi bạn chưa duyệt.
- **Coder không tự chấm mình.** Nó chỉ *claim*; một tester độc lập, chỉ đọc, đưa ra kết luận kèm bằng chứng.
- **Vòng lặp dừng có lý do:** mọi thứ pass, hết ngân sách hoặc số session, bị kẹt, hoặc cần bạn trả lời.

Plugin dựa trên [long-running agent harness](https://www.anthropic.com/research/effective-harnesses-for-long-running-agents) của Anthropic và Ralph loop của Geoffrey Huntley.

## Cài đặt

Cần Claude Code, `bash`, `git` (đã đặt `user.name` và `user.email`) và `jq`, trên macOS hoặc Linux.

```bash
claude plugin install wreck-it-ralph --marketplace hllj/wreck-it-ralph
```

Cách cài một bước này cần Claude Code 2.1.275 trở lên. Bản cũ hơn, cài từ thư mục trên máy và phạm vi cài đặt: xem [tài liệu tham khảo](docs/reference.vi.md#cài-đặt-và-nâng-cấp). Kiểm tra bằng `/wreck-it-ralph:help`.

Để cập nhật, chạy `claude plugin update wreck-it-ralph@wreck-it-ralph`, rồi `/wreck-it-ralph:setup --refresh` trong từng dự án.

## Bắt đầu nhanh

Chạy các lệnh sau trong Claude Code, tại thư mục dự án.

### 1. Khởi tạo dự án

```
/wreck-it-ralph:init "Web app todo có đăng nhập và danh sách"
```

Lệnh hỏi vài câu, ghi `.harness/GOAL.md` và soạn các feature đầu tiên. Dự án mới bắt đầu từ phần nền tảng. **Đọc `.harness/feature_list.json` trước khi chọn "Finalize"**: lựa chọn đó khoá danh sách. Với code có sẵn, thêm `--brownfield`.

### 2. Thêm feature

```
/wreck-it-ralph:add "Export một danh sách ra CSV"
```

Planner soạn nháp feature và hỏi những gì làm đổi kết quả. Trước khi duyệt, bạn thấy:

| Bạn thấy | Nghĩa là |
|---|---|
| **Examples** | đầu vào và kết quả mong đợi, được replay trên app đang chạy |
| **Assumptions** | những lựa chọn chưa ai hỏi bạn; coder làm theo |
| **Lệnh verify** | lệnh shell mà harness sẽ chạy |

Chọn "Change something" để sửa bất kỳ mục nào.

### 3. Chạy vòng lặp

```
/wreck-it-ralph:run              # ngay trong session này
/wreck-it-ralph:run-headless     # không giám sát
```

Khi chạy không giám sát, agent sửa file và chạy lệnh mà không hỏi từng lần. Đặt ngân sách (`budget` trong `.harness/config.json`) và dùng sandbox hoặc một bản checkout bỏ đi được.

### 4. Theo dõi

```
/wreck-it-ralph:status                      # tiến độ, câu hỏi, proposal
/wreck-it-ralph:backlog                     # duyệt, từ chối, đổi ưu tiên
/wreck-it-ralph:backlog answer F012 "..."   # trả lời câu hỏi của vòng lặp
/wreck-it-ralph:cancel                      # dừng sau session hiện tại
```

Nếu câu trả lời trái một giả định đã khoá, hãy duyệt proposal sửa giả định đó trước, rồi mới trả lời.

## Các lệnh khác

Mọi lệnh có tiền tố `/wreck-it-ralph:`. Tùy chọn xem ở [tài liệu tham khảo](docs/reference.vi.md#lệnh).

| Lệnh | Dùng để |
|---|---|
| `doctor` | kiểm tra công cụ, config và wrapper khi có gì đó không ổn |
| `trust` | xem lại lệnh và quyền mà config của repo mang vào, trước khi vòng lặp chạy chúng |
| `demo <ID>` | replay example của một feature và so kết quả mong đợi với thực tế |
| `example <ID> "<case>"` | đề xuất thêm một example cho feature |
| `intake` | biến issue GitHub có nhãn thành proposal |
| `trigger` | tự chạy theo lịch hoặc khi CI fail |
| `ralph "<prompt>"` | lặp một việc trong session hiện tại đến khi kiểm tra của nó pass (`cancel-ralph` để dừng) |

## An toàn

- `init` từ chối dự án git còn thay đổi chưa commit, vì commit của harness gồm mọi thứ trong cây.
- Vòng lặp không khởi động khi bạn chưa tin config và các lệnh của nó.
- Quyền duyệt thuộc về bạn. Nội dung từ issue và nguồn ngoài bị coi là không đáng tin.

## Giới hạn đã biết

- **Pre-release**, mới chạy trên dự án nhỏ. Một phần hỗ trợ coverage (runner của Node, Go) chưa chạy trên dự án thật.
- **`/init` kém cẩn thận hơn `/add`:** feature của nó không có assumptions, và câu hỏi "Finalize" rút gọn nội dung sẽ khoá.
- **Test:** replay chỉ hỗ trợ `http` và `cli` (không có adapter trình duyệt); chưa có mutation testing.
- **Sprint contract** là tính năng thử nghiệm, mặc định tắt: đắt hơn nhiều trong lần đo duy nhất, và contract đã duyệt không mở lại được.

Danh sách đầy đủ ở [tài liệu tham khảo](docs/reference.vi.md#giới-hạn-đã-biết) và [CHANGELOG.md](CHANGELOG.md).

## Tài liệu

| Tài liệu | Nội dung |
|---|---|
| [docs/reference.vi.md](docs/reference.vi.md) | lệnh, session, backlog, ngân sách, coder song song, rollout, extension, cấu hình, an toàn |
| [docs/testing-and-verification.vi.md](docs/testing-and-verification.vi.md) | các ý tưởng về test, giải thích đơn giản |
| [docs/guide.html](docs/guide.html) | hướng dẫn trực quan, tiếng Anh (mở bằng trình duyệt) |
| [CHANGELOG.md](CHANGELOG.md) | thay đổi của từng phiên bản, tiếng Anh |

## Giấy phép và ghi công

Apache-2.0 (xem [LICENSE](LICENSE) và [NOTICE](NOTICE)). Dẫn xuất từ plugin Ralph Loop của Anthropic. Kỹ thuật Ralph Wiggum được ghi công cho Geoffrey Huntley, và thiết kế harness cho bài viết về long-running agents của Anthropic.
