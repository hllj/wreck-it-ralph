# Roadmap v5: Intent Contract và Sprint Contract

Trạng thái: **I1 đã implement và chạy thử với agent thật; I2 đã implement; C1, C2, C3 đã implement; C4 đã đo (xem "Kết quả C4": giữ mặc định `off`); các mốc khác là thiết kế, chưa implement.** Sprint Contract là tính năng **thử nghiệm**: mặc định `off`, không phát triển tiếp phần thương lượng, và contract đã duyệt hiện không mở lại được (chỉ thành `stale` khi spec đổi). Việc làm rõ ý định chuyển sang lúc thêm feature: [thiết kế](superpowers/specs/2026-11-30-add-clarify-intent-design.md). Sprint Contract học từ bài Anthropic Engineering "Harness design for long-running application development" (24/03/2026), nơi generator và evaluator thống nhất tiêu chí "xong" **trước khi** viết code. Intent Contract (phỏng vấn người dùng ở `/init` và `/add`) là phần bổ sung của repo này, không có trong phần tóm tắt bài gốc đã dùng.

## Hai lớp contract

| Lớp | Giữa ai | Chốt điều gì | Khi nào | Lưu ở |
|---|---|---|---|---|
| Intent contract | Người dùng và planner | Muốn **gì**: hành vi, examples, expected | `/init`, `/add` | `feature_list.json` (khóa); bối cảnh ở `.harness/GOAL.md` (không khóa) |
| Sprint contract | Coder và reviewer | Làm và kiểm **thế nào** | Ngay trước khi code | `.harness/contracts/<ID>.json` |

Lớp sau chỉ được thêm tiêu chí, không sửa lớp trước. Giá trị chính của lớp đầu: **người dùng xác nhận examples trước khi chúng bị khóa**, thay vì agent tự viết đề bài rồi tự khóa.

## Lớp 1: Intent contract

### Nguyên tắc phỏng vấn

1. **Đề xuất trước, hỏi sau.** Planner soạn nháp (feature, examples, expected) để người dùng xác nhận hoặc sửa. Không bắt họ viết từ con số không.
2. **Chỉ hỏi câu làm thay đổi expected output hoặc phạm vi.** Chuyện cách code để agent tự quyết.
3. **Có phương án đề xuất và lối thoát.** Mỗi câu kèm các lựa chọn, đánh dấu đề xuất, và "bạn tự quyết" (ghi thành assumption).
4. **Giới hạn vòng.** Tối đa 2 vòng, mỗi vòng tối đa 3 câu (như `/add` hiện nay). Feature nhỏ, rõ thì chỉ xác nhận một lần.
5. **Ai hỏi:** subagent không nói chuyện với người dùng. Lệnh ở phiên chính hỏi hộ bằng `AskUserQuestion` **ngay trong cùng lượt**, vì quyền của lệnh hết khi lượt kết thúc (phát hiện khi chạy thật: ghi file sau câu trả lời gõ trong chat bị từ chối). Không có công cụ này thì planner tự quyết và proposal để chờ duyệt.
6. **Không người trực thì không hỏi.** `--no-interview`, headless, intake và nguồn ngoài giữ hành vi hiện tại: agent quyết và liệt kê assumption.

Ví dụ một vòng:

```
Yêu cầu: "thêm export CSV"
1. Danh sách rỗng? (a) file chỉ có header, exit 0 [đề xuất]  (b) báo lỗi, exit 1
2. Ví dụ này đúng ý bạn? `todo export --format csv` -> stdout bắt đầu bằng `id,title,done`
3. Ngoài phạm vi: import CSV. Đúng không?
```

### `/add`: giữ bản nháp giữa các vòng

Hiện planner trả `QUESTIONS:` thì **không** trả JSON, nên planner mới ở vòng sau làm lại từ đầu. Đổi giao thức:

- Planner trả `QUESTIONS:` kèm một khối `json` dưới nhãn `DRAFT:`. Có `QUESTIONS` thì khối đó **không** được file thành proposal.
- Lệnh lưu nháp vào `.harness/tmp/draft.json`, đưa nháp cùng câu trả lời cho planner vòng sau.
- Hết vòng hoặc hết câu hỏi: planner trả payload cuối, lệnh hiển thị **từng example với expected** (không chỉ description và `verify`) trước khi hỏi approve.
- `--approve` không bỏ qua phỏng vấn; muốn bỏ dùng `--no-interview`.

### Nguồn của example

Thêm trường tùy chọn `confirmed_by`: `user` (người dùng đã thấy đúng example đó và đồng ý) hoặc `planner` (mặc định). Validator hiện không chặn key lạ trong example, nên tương thích ngược.

- Trường này chỉ là **thông tin**, không phải cơ chế bảo mật: do agent ghi nên có thể sai. Quyền khóa spec vẫn là `/backlog approve` của người.
- Sửa nội dung example thì `confirmed_by` trở về `planner`.
- Reviewer và tester dùng nó để phân biệt ý người dùng thật với phỏng đoán.

### `/init` cho greenfield (project mới hoàn toàn)

1. Lệnh `/init` phỏng vấn ngắn (mục tiêu, người dùng, ngoài phạm vi, ràng buộc), ghi `.harness/GOAL.md` sau khi scaffold và trước khi gọi initializer.
2. Initializer đọc nó, chọn stack, viết `init.sh` và đề xuất **feature nền tảng** để thiết lập codebase. Initializer vẫn không implement: coder dựng, tester kiểm như mọi feature.

   | Feature nền tảng (ví dụ) | Kiểm bằng |
   |---|---|
   | Skeleton: manifest, cấu trúc thư mục, build/chạy được | lệnh build hoặc run exit 0 |
   | Test runner và lint | lệnh test, lint exit 0 |
   | Luồng mỏng nhất chạy từ đầu đến cuối | một example replay được |

   Chỉ tạo feature mà stack và preset thực sự cần; project nhỏ có thể gộp thành một.
3. Người dùng review danh sách trước khi finalize.
4. Sau finalize: `/init` hướng người dùng chạy `/add` cho feature đầu tiên (không lồng luồng `/add` vào `/init`, để quyền và proposal của hai lệnh tách bạch). Feature sản phẩm đầu tiên `depends_on` feature nền tảng. Người dùng dừng lúc nào cũng được.

### `/init` cho brownfield (project đã có)

1. **Khảo sát (không sửa code sản phẩm).** Initializer đọc README, cấu trúc, CI, test, git log, rồi chạy build/test hiện có. Kết quả:
   - nháp `.harness/GOAL.md`, mỗi mục gắn `observed` (có bằng chứng: file, lệnh) hoặc `inferred` (suy đoán);
   - `.harness/survey.md`: tình trạng hiện tại (stack, cách chạy, cái gì pass/fail, rủi ro);
   - nháp backlog: baseline features (`claimed`, `source: baseline`) và các việc còn thiếu hay đang hỏng.
2. **Review.** Lệnh trình bày nháp, hỏi trước hết về các mục `inferred` và mục tiêu sắp tới. Với baseline: hỏi hành vi nào là **đúng ý**, hành vi nào là bug, để không khóa bug thành expected.
3. **Đưa vào backlog sau review.** Chỉ phần được đồng ý mới vào `feature_list.json` rồi finalize. Việc phát hiện thêm sau đó đi qua `/add` hoặc proposal.

Review đặt **trước** finalize vì finalize khóa spec và validator yêu cầu ít nhất một feature.

`--no-interview` (cả hai trường hợp): hành vi như hiện nay, `GOAL.md` ghi các assumption.

### GOAL.md: tài liệu sống, không khóa

```markdown
## Mục tiêu
## Người dùng
## Ngoài phạm vi
## Ràng buộc
## Quyết định đã chốt   (ngày, nguồn: user | assumption)
```

- **Không khóa hash.** Cập nhật thường xuyên, lịch sử theo dõi bằng git.
- **Ai ghi:** chỉ lệnh ở phiên chính (`/init`, `/add`, `/backlog answer`), sau khi người dùng thấy diff và đồng ý. Coder, tester, planner, curator chỉ đọc và đề xuất. Lý do: reviewer dùng file này để bắt mâu thuẫn, agent tự sửa được thì có thể sửa đề cho khớp bài làm.
- **Khi nào cập nhật:** sau khi approve proposal làm đổi mục tiêu, phạm vi hay ràng buộc; sau khi người dùng trả lời một câu hỏi sản phẩm. Phần lớn `/add` không cần đổi gì.
- **Thứ tự ưu tiên:** feature và examples đã khóa là chuẩn để verify. `GOAL.md` không âm thầm ghi đè chúng. Khi đổi `GOAL.md`, planner rà backlog và đề xuất `amend`/`drop` cho feature mâu thuẫn.
- **Không chứa trạng thái hiện tại.** Tiến độ đã có ở `feature_list.json` và `progress.md`; chép sang sẽ lệch. `survey.md` chỉ là ảnh chụp lúc init.
- Giữ ngắn: quyết định bị thay thế thì xóa, git giữ lịch sử.
- Run song song (worktree): chỉ phiên chính ghi nên không phát sinh conflict từ agent.

---

## Định cỡ feature

**Vấn đề:** feature chia quá nhỏ tạo quá nhiều vòng coder và tester. Mỗi feature tốn chi phí cố định (coder khởi động từ ngữ cảnh trống, tester verify và thử thêm). Initializer đã có quy tắc chống chia vụn từ 0.0.6; planner trước đây chỉ có giới hạn trên.

**Nguyên tắc:** độ mịn nằm ở **tiêu chí và examples**, không nằm ở số feature.

| Việc | Trạng thái |
|---|---|
| Planner: feature đáng một phiên coder cộng một phiên tester; gộp lỗi, biên và các phần không dùng riêng được; chỉ tách khi giao độc lập được hoặc không vừa một phiên; tự rà các cặp phụ thuộc chung `tags` | đã sửa `agents/planner.md`, chưa chạy thử với agent thật |
| Planner: examples 1-2 cho feature hẹp, đến khoảng 6 cho feature gộp | đã sửa, cùng trạng thái trên |
| Initializer: nới số examples tương tự (hiện vẫn ghi 1-2) | chưa làm |
| Gộp backlog đang có: một proposal `drop` + `add`/`amend`, chỉ cho feature chưa pass | chưa làm |
| Tester: chỉ fail khi trái `description` hoặc contract, phát hiện khác thành proposal | một phần: chỉ áp dụng khi kiểm lại một feature đã fail |

**Đo:** số phiên và token trên mỗi feature pass (ledger), số attempt mỗi feature, trước và sau thay đổi. Feature quá lớn sẽ lộ ra ở số attempt và đề xuất tách từ coder.

**Chưa làm:** cho coder làm nhiều feature trong một phiên. Gate tính coverage và regression theo phiên nên một lỗi làm fail cả nhóm.

---

## Lớp 2: Sprint contract

Từ đây đến phần "Verify theo contract" nói về lớp 2.

## Vấn đề

Hiện contract của feature (`description`, `steps`, `verify`, `examples`) do initializer/planner viết **một lần rồi khóa**. Coder không có cơ hội nói "chỗ này mơ hồ" hay "thiếu case lỗi" trước khi code. Lỗi spec chỉ lộ ra sau khi đã code xong: tốn một attempt, hoặc tệ hơn là tester không bắt được vì examples quá mỏng.

Bài gốc: spec cố tình ở mức cao, contract là cầu nối sang tiêu chí kiểm thử được. Generator đề xuất trước, evaluator duyệt, lặp đến khi đồng thuận. Giao tiếp qua file. Mỗi tiêu chí có ngưỡng cứng, một tiêu chí fail là cả sprint fail. Bài **không** nói số vòng tối đa, định dạng file hay ngưỡng cụ thể: phần đó là thiết kế của repo này.

## Nguyên tắc

1. **Contract bổ sung, không thay thế examples khóa.** `examples` từ initializer vẫn là sàn. Contract chỉ được **thêm** ràng buộc, không bỏ hay làm yếu cái đã khóa.
2. **Vòng phản hồi đóng, con người chỉ vào khi cần quyết định nghiệp vụ.** Không bắt người duyệt từng contract.
3. **Giới hạn vòng.** Không thương lượng vô hạn: quá `max_rounds` thì `needs_human`.
4. **Reviewer không tin lời coder.** Reviewer chạy trong ngữ cảnh mới, chỉ đọc spec và contract, không đọc lý lẽ của coder.
5. **Bật theo độ phức tạp.** Bài gốc bỏ sprint khi model đủ mạnh: mỗi bước thêm vào harness là một giả định về điều model chưa làm được, nên phải tắt được.

## Workflow

```
planner/initializer  ->  feature (spec khóa, examples khóa)
        |
        v
[1] coder  (mode: contract)   viết đề xuất, KHÔNG sửa code
        |  propose
        v
[2] reviewer (tester, read-only)   duyệt contract
        |-- approved        -> contract bị khóa (hash) -> [3]
        |-- needs_revision  -> quay lại [1], round += 1 (tối đa max_rounds)
        |-- needs_human     -> status feature = needs_human, ghi câu hỏi (dùng `ask`)
        v
[3] coder  (mode: implement)  RED -> GREEN theo examples + contract
        |  claim
        v
[4] tester (mode: verify)     chấm từng tiêu chí của contract + examples khóa
```

Bước [2] dùng lại **vai tester ở chế độ chỉ-đọc** (đã có `tester.read_only`), không thêm agent thứ tư. Chỉ khi cấu hình cần mô hình khác nhau mới tách `evaluator` riêng.

## Ba trạng thái duyệt

| Trạng thái | Nghĩa | Hệ quả |
|---|---|---|
| `approved` | Contract hợp lệ | Khóa contract, coder sang implement |
| `needs_revision` | Coder cần chỉnh | Kèm danh sách lỗi cụ thể theo checklist; round tăng 1 |
| `needs_human` | Cần quyết định nghiệp vụ | Feature chuyển `needs_human` qua cơ chế `ask` hiện có; loop đi tiếp feature khác |

Tự động chuyển `needs_revision` thành `needs_human` khi `round > max_rounds`, hoặc khi hai vòng liên tiếp reviewer nêu **cùng một** lỗi (coder không sửa được).

## Schema contract

Nội dung lưu ở `.harness/contracts/<ID>.json`, không đụng `feature_list.json` đã khóa. Đã implement khác bản nháp ban đầu: `state`, `round` và các hash nằm ở file riêng `<ID>.state.json` do `contract.sh` ghi (file nội dung do coder viết và không được chứa chúng); mỗi tiêu chí có `covers` (số thứ tự bước) để script kiểm độ phủ. Duyệt khóa cả hash spec của feature: spec đổi thì contract cũ thành `stale`. Hash chỉ bắt được thay đổi vô ý, không chống giả mạo vì agent ghi được vào `.harness/`; C2 cần gate tự chụp và so như guard `GOAL.md`.

```json
{
  "feature": "F007",
  "scope": {
    "in": ["POST /api/checkout rejects empty cart"],
    "out": ["payment provider integration"]
  },
  "criteria": [
    {
      "id": "C001",
      "text": "Empty cart returns 400 with error message",
      "kind": "example",
      "ref": "EX001",
      "covers": [1]
    },
    {
      "id": "C002",
      "text": "Cart with 101 items is rejected",
      "kind": "proposed_example",
      "example": {"input": {"items": 101}, "expect": {"status": 422}, "assertions": {"status": "exact"}}
    },
    {
      "id": "C003",
      "text": "Order total is unchanged after a rejected request",
      "kind": "verify",
      "command_ref": "verify[0]"
    }
  ],
  "verification": "replay examples against the running app; run verify commands",
  "assumptions": ["Max cart size is 100 (not stated in description)"],
  "open_questions": []
}
```

- `kind`: `example` (tham chiếu example đã khóa), `proposed_example` (example mới, cùng schema `input/expect/assertions` và cùng quy tắc: kiểm tra được bằng máy, không chứa lệnh shell), `verify` (tham chiếu lệnh `verify` đã có), `probe` (hành vi tester phải thử, mô tả bằng lời kèm điều kiện quan sát được).
- `assumptions` là chỗ coder nói thẳng điều spec không nói. Reviewer quyết: chấp nhận, bắt sửa, hay `needs_human` nếu là quyết định sản phẩm.
- Review lưu ở `.harness/contracts/<ID>.review-<round>.json`: `{"verdict": "...", "findings": [{"criterion": "C002", "issue": "..."}]}`. Hai bên giao tiếp qua file, giống bài gốc.
- Khi `approved`: ghi `approved_sha256` vào file state. Mọi thay đổi nội dung sau đó là lỗi.

## Checklist của reviewer

Reviewer trả `needs_revision` nếu bất kỳ mục nào sai, `needs_human` nếu lỗi nằm ở spec hoặc ở quyết định sản phẩm:

1. **Phủ spec**: mỗi bước trong `steps` và mỗi ý trong `description` có ít nhất một tiêu chí.
2. **Máy kiểm được**: mọi tiêu chí có `expect` hoặc điều kiện quan sát cụ thể. Cấm "works correctly".
3. **Không yếu đi examples khóa**: mọi example khóa đều được tham chiếu, không bị bỏ hay nới `assertions`.
4. **Có đường lỗi và biên**: ít nhất một case lỗi hoặc biên cho mỗi đầu vào do người dùng kiểm soát.
5. **Không mâu thuẫn**: tiêu chí không đối chọi nhau, không đối chọi `description` hay `GOAL.md`, và không vượt scope của feature (không kéo feature khác vào).
6. **Assumption hợp lý**: mỗi assumption hoặc chấp nhận được như mặc định nhỏ, hoặc là quyết định sản phẩm (thì `needs_human`). Assumption trái với quyết định đã chốt trong `GOAL.md` hoặc example `confirmed_by: user` luôn bị từ chối.
7. **Chiến lược kiểm chứng chạy được** với `replay.*` và `verify` hiện cấu hình.

Mục 1, 2, 3 có thể kiểm bằng script (`contract.sh lint`) trước khi gọi LLM, để tiết kiệm chi phí và khỏi phụ thuộc vào tính khoan dung của reviewer (bài gốc ghi evaluator mặc định dễ dãi).

## Verify theo contract

Tester ở bước [4]:
- Chạy examples khóa (như hiện nay) **và** mọi tiêu chí `proposed_example`, `verify`, `probe` của contract.
- **Ngưỡng cứng**: một tiêu chí fail là `FAIL` cả feature, kèm id tiêu chí trong report. Không có điểm trung bình.
- Không được tự thêm hay bỏ tiêu chí để hợp thức hóa kết quả; phát hiện mới đi qua `/backlog` như hiện nay.
- Report ghi `contract_sha256` và số tiêu chí pass/fail theo `criteria[].id`.

Contract được duyệt **chỉ** chạm vào tester qua dữ liệu, nên cổng "No evidence, no PASS" giữ nguyên.

## Đã implement ở C2 (khác bản nháp bên dưới)

- Không thêm bước vào `pipeline` và không có `mode`/`when` mới. `step.sh contract next` quyết định bước kế (`propose`, `review`, `done`, `escalated`, `blocked`); hai bước ảo `contract` (coder) và `contract-review` (tester) chạy trước pipeline, model riêng qua `contract.proposer_model`/`reviewer_model`.
- Gate ghi các lần duyệt nó thấy vào `.harness/.contracts_gate.json` (gitignore). Clone mới mất file này nên contract được duyệt lại.
- Bật contract thì chạy một coder mỗi lần.

## Đã implement ở C3

- `report.sh --criteria <file>`: `[{id, status: pass|fail|not_run, observed}]`. `pass` bị từ chối nếu contract không còn được duyệt hoặc có tiêu chí chưa pass. Tiêu chí `example` lấy kết quả từ replay (tester chỉ được đánh `fail`). Không nhận tiêu chí ngoài contract.
- Report ghi `contract: {sha256, total, passed, failed, not_run, criteria[]}`. Gate cuối phiên đòi report pass của đúng phiên, đúng hash, đủ tiêu chí; `feature-list.sh pass` gọi thẳng sẽ bị reset.
- Tiêu chí fail được ghi vào note và đưa vào task của coder ở lần thử sau.
- Giới hạn: `observed` do tester tự khai; script không chạy lại `proposed_example`, `verify`, `probe`.
- Chạy thử (2026-11-30, Claude thật, chỉ hai bước contract trên CLI todo mẫu, một feature): đề xuất, `needs_revision` với 4 lỗi cụ thể, sửa, `approved` ở vòng 2; 5 lần gọi agent trong đó 4 là contract, khoảng 3 phút, 1,06 USD. Phát hiện: reviewer duyệt contract đòi đổi `replay.command` và thêm wrapper; prompt đã sửa thành `needs_human`. Chạy lại lần hai không đề xuất đổi cấu hình (export `TODO_FILE` khi verify) và được duyệt ở vòng 2, 0,96 USD, nên quy tắc mới chưa được kiểm chứng.
- Chạy trọn vòng (2026-11-30, Claude thật, agent con được toàn quyền Bash, cùng CLI todo mẫu, spec có `setup` để replay tự cô lập): contract duyệt ở vòng 2, coder implement, tester chạy tay C002–C009 và pass cả 9 tiêu chí trong một session; 6 lần gọi agent, khoảng 3 phút, 1,19 USD, trong đó contract 0,82 USD (khoảng 69%). Chạy lại độc lập 6 `proposed_example` bằng script riêng: pass cả 6.
- Vòng fail rồi sửa: dùng lại contract đã duyệt, lần implement đầu là code cài sẵn lỗi (nhận text rỗng nhưng vẫn qua EX001). Tester thật đánh fail đúng C003, coder thật (leo thang lên opus) sửa theo tiêu chí fail trong task, tester pass ở session 2; 3 lần gọi agent thật, 0,75 USD.
- Phát hiện: prompt đề xuất contract không nói hình dạng `example`, bản nộp đầu bị từ chối và agent phải grep file harness. Đã thêm hai mẫu vào prompt coder và vào thông báo lint (mới test bằng bộ test, chưa chạy lại với agent thật).
- Chưa chạy: `/run` tương tác theo contract, `needs_human` và `max_rounds` với agent thật, dự án lớn hơn một feature.

## Kết quả C4 (2026-11-30)

Cách đo: CLI ghi chi tiêu (python3), 4 feature (2, 3, 4, 5 steps), mỗi feature một example happy path khóa. Hai lần với `mode: off`, hai lần với `mode: all`, model mặc định, agent con thật. Chấm bằng 35 kiểm thử ẩn viết từ spec (lời giải mẫu pass 35/35, bản cài lỗi bị bắt); agent không đọc chúng (đã soát lệnh trong transcript). Khi contract bị đẩy lên người, người đo trả lời một câu trung lập ("áp dụng góp ý còn lại") rồi chạy tiếp.

| | off (2 lần) | all (2 lần) |
|---|---|---|
| Chi phí | 1,47 và 1,61 USD | 7,33 và 6,37 USD (khoảng 4,4 lần) |
| Thời gian agent | 5,0 và 5,4 phút | 24,3 và 20,9 phút (khoảng 4,3 lần) |
| Số lần gọi agent | 8 và 8 | 28 và 32 |
| Kiểm thử ẩn | 35/35, 35/35 | 35/35, 35/35 |
| Phải hỏi người | 0, 0 | 1, 3 (4 trên 8 feature) |
| Tester đánh fail | 0, 0 | 1, 0 |

Chi phí trung bình mỗi feature (off / all, USD): F001 0,50 / 2,46; F002 0,30 / 1,14; F003 0,41 / 1,81; F004 0,35 / 1,46.

- Bước contract chiếm khoảng 53% chi phí ở `all` (review 2,5 USD, đề xuất 1,16 USD mỗi lần chạy). Coder và tester cũng đắt hơn khoảng 2 lần so với `off`, vì phải làm và chấm 12-39 tiêu chí.
- Reviewer bắt sửa ngay vòng đầu ở cả 8/8 feature (21 lần review, 13 `needs_revision`). Cả 4 lần hỏi người đều do hết `max_rounds`, không có `needs_human`. Các câu hỏi đọc được là góp ý mới ở vòng 2 (thiếu kiểm thử, contract tự mâu thuẫn), không phải quyết định sản phẩm. Chạy không người giám sát, một lần dừng ngay feature đầu với 0 feature xong.
- Chất lượng: backlog này không phân biệt được hai chế độ (đều đạt trần). Kiểm tra thêm sau khi chạy (không nằm trong kế hoạch): một tester ở `all` phát hiện `total` hỏng với số từ 4300 chữ số, coder sửa; cả hai lần `off`, lần `all` còn lại và lời giải mẫu đều có lỗi này. Một đề xuất backlog khác từ `all` nêu CSV lỏng dấu ngoặc kép, là câu hỏi sản phẩm thật.
- 21 lần review, 21 bản đề xuất được nhận, 0 lần bị từ chối vì sai hình dạng `example` (1 lần lint từ chối vì lý do khác): sửa prompt ở C3 có tác dụng.
- Giới hạn: mỗi chế độ 2 lần, một backlog nhỏ, spec viết chặt; kiểm thử ẩn do cùng người viết spec; bốn lần chạy song song; một lần gọi agent treo khoảng 10 phút do lệnh shell của chính agent (ảnh hưởng thời gian thực, nên bảng dùng thời gian agent). Tổng chi phí đo 16,78 USD.

Khuyến nghị:

- Giữ mặc định `off`. Không đặt `auto` làm mặc định: ước tính `auto` (`min_steps: 3`) trên backlog này tốn khoảng 4,9 USD (3,2 lần `off`), và bỏ qua đúng F001, feature duy nhất lộ lỗi thật. Số steps là chỉ báo rủi ro kém trong mẫu này (một trường hợp).
- Dùng lớp 2 theo từng feature rủi ro cao: `mode: auto`, `min_steps` rất lớn, đặt `"contract": true` trên feature cần.
- Trước khi xét lại mặc định: tách góp ý chặn và góp ý khuyên để vòng cuối không đẩy lên người vì thiếu kiểm thử nhỏ; script tự chạy `proposed_example`; đo lại trên backlog lớn hơn, spec mơ hồ hơn, nơi `off` thực sự có lỗi.

## Sửa reviewer sau C4

- Mỗi góp ý có `severity`: `blocking` hoặc `advisory` (thiếu thì tính là `blocking`). `needs_revision` và `needs_human` bắt buộc có ít nhất một góp ý chặn; `approved` chỉ được kèm góp ý khuyên.
- Chặn: step hoặc quy tắc của spec không có kiểm thử nào, tiêu chí không quan sát được, mâu thuẫn khiến bản đúng bị fail hoặc bản sai được yêu cầu, làm yếu example khóa, vượt phạm vi feature, giả định sai, không verify được. Còn lại là khuyên.
- Vòng sau nhận danh sách góp ý chặn của vòng trước và được dặn: điểm đáng lẽ nêu được từ trước thì chỉ là khuyên. Vòng cuối được báo là `needs_revision` sẽ dừng feature chờ người.
- Góp ý khuyên của lần duyệt đi vào task của coder và tester dưới dạng ghi chú (`contract.sh notes <ID>`), không phải tiêu chí. Câu hỏi đẩy lên người và việc phát hiện góp ý lặp chỉ tính góp ý chặn.
- Script chỉ kiểm hình thức. Việc phân loại đúng vẫn là phán đoán của reviewer; mới test bằng agent giả, **chưa đo lại với agent thật**, nên chưa biết tỷ lệ đẩy lên người có giảm không.
- Đánh đổi: một lỗ hổng thật bị phát hiện muộn có thể chỉ thành ghi chú.

## Cấu hình

Thử nghiệm: để `mode: off` trừ khi chấp nhận các giới hạn ở đầu tài liệu.

```json
"contract": {
  "mode": "off",
  "max_rounds": 2,
  "min_steps": 3,
  "require_review": true
}
```

- `mode`: `off` (mặc định, giữ hành vi cũ), `auto` (chỉ feature có `steps >= min_steps` hoặc gắn `"contract": true`), `all`.
- Pipeline thêm bước có điều kiện, dùng cơ chế `when` hiện có (cần thêm giá trị mới như `contract_pending`, `contract_review`):

```json
"pipeline": [
  {"agent": "coder",  "mode": "contract",  "blocking": true, "when": "contract_pending"},
  {"agent": "tester", "mode": "review",    "blocking": true, "when": "contract_proposed"},
  {"agent": "coder",  "mode": "implement", "blocking": true},
  {"agent": "tester", "mode": "verify",    "blocking": true, "when": "claimed"},
  {"agent": "curator", "blocking": false, "every": 10}
]
```

Tên trường `mode` và các giá trị `when` mới là đề xuất; cần khớp với cách `harness-step.sh` đọc `plan`/`task`/`spawn-info` (xem "Ghi chú từ code").

## Thay đổi theo file

| File | Thay đổi |
|---|---|
| `commands/add.md` | vòng phỏng vấn giữ nháp, `--no-interview`, hiển thị examples trước khi approve, gắn `confirmed_by` |
| `agents/planner.md` | đề xuất trước hỏi sau; trả `QUESTIONS` kèm `DRAFT`; đọc `GOAL.md` |
| `commands/init.md` | phỏng vấn, ghi `GOAL.md` (cần thêm quyền ghi vào `allowed-tools`), review trước finalize, chuyển sang luồng `/add`, `--no-interview` |
| `agents/initializer.md` | đọc `GOAL.md`; greenfield tạo feature nền tảng; brownfield khảo sát, viết nháp `GOAL.md`, `survey.md`, backlog |
| `commands/backlog.md` | sau approve/answer đổi mục tiêu hay phạm vi: đề xuất diff `GOAL.md` |
| `commands/intake.md` | giữ nguyên: nguồn ngoài không được hỏi |
| `scripts/contract.sh` (mới) | `propose`, `review`, `show`, `lint`, `status`; ghi hash khi approved; từ chối sửa contract đã khóa |
| `scripts/feature-list.sh` | `claim` từ chối khi `contract.mode` bật cho feature mà contract chưa `approved`; `show` in tóm tắt contract |
| `scripts/harness-step.sh` | điều kiện `when` mới; `task` cho từng mode; tính `round`; chuyển `needs_revision` thành `needs_human` khi quá vòng |
| `agents/coder.md` | thêm mục "Contract mode": chỉ viết đề xuất, không sửa code; chỉ được thêm tiêu chí; mọi mơ hồ ghi vào `assumptions` hoặc `open_questions` |
| `agents/tester.md` | thêm "Review mode" (chỉ-đọc, checklist ở trên, không đọc lý lẽ của coder) và "Verify mode" chấm theo `criteria[]` |
| `templates/config.json` | khối `contract` (mặc định `off`) |
| `scripts/harness-doctor.sh`, `harness-status.sh` | báo contract đang ở trạng thái nào và vòng thứ mấy |
| `docs/`, `README*.md`, `CHANGELOG.md` | mô tả tính năng, ghi là pre-release |

## Kế hoạch theo mốc

Thứ tự: lớp 1 trước (thay đổi nhỏ, lợi ích rõ), rồi lớp 2.

- **I1 (`/add`):** giao thức `QUESTIONS` + `DRAFT`, hiển thị examples, `confirmed_by`, `--no-interview`. Test: trường mới qua `validate`; chạy tay các nhánh có hỏi, không hỏi, hết vòng, intake.
- **I2 (`/init`):** `GOAL.md` sống, phỏng vấn, feature nền tảng cho greenfield, khảo sát và review cho brownfield, nối sang luồng `/add`. Test greenfield, brownfield (review đồng ý một phần), `--no-interview`.
- **C1 (lõi, không LLM):** schema, `contract.sh propose/show/lint`, hash khóa, `claim` gate. Test bằng `tests/run-tests.sh` với contract giả.
- **C2:** pipeline `when`/`mode`, vòng `needs_revision`, giới hạn vòng, chuyển `needs_human`. Test với agent giả (stub) cho từng nhánh `approved`, `needs_revision`, `needs_human`, quá vòng, lặp lỗi.
- **C3:** prompt coder (contract mode) và tester (review, verify). Chạy thử một dự án mẫu ở `mode: all`, đọc trace.
- **C4:** đo chi phí so với `off` trên cùng backlog (đã có lớp 1); quyết định lớp 2 còn cần đến mức nào và có để `auto` làm mặc định không.

## Rủi ro và cách giảm

| Rủi ro | Giảm |
|---|---|
| Reviewer dễ dãi, duyệt hết | `lint` bằng script chạy trước; hiệu chỉnh reviewer bằng cơ chế `calibration` hiện có; checklist cụ thể thay vì "xem có ổn không" |
| Coder viết contract dễ để lách | Chỉ-thêm, không bỏ examples khóa; tester vẫn chấm examples khóa độc lập |
| Chi phí tăng (bài gốc: harness đắt hơn hơn 20 lần, không tách riêng phần contract) | `mode: auto` theo kích thước; `max_rounds` nhỏ; đo ở C4 |
| Vòng lặp vô ích | `max_rounds`, phát hiện lỗi lặp lại, chuyển `needs_human` |
| Contract đổi sau khi duyệt | hash + `contract.sh` từ chối; tester so hash trước khi chấm |
| Contract làm lệch spec | Mục 5 checklist; mâu thuẫn với `description` luôn là `needs_human`, không tự sửa spec |
| Hỏi quá nhiều, người dùng bỏ qua | Giới hạn vòng, chỉ hỏi câu đổi expected, "bạn tự quyết" |
| Người dùng gật đại, `confirmed_by: user` mất ý nghĩa | Hiển thị ít example, mỗi cái ngắn; không đánh dấu `user` nếu chỉ approve gộp |
| Examples cho web không replay được (chưa có adapter playwright) | Tester kiểm bằng tay như hiện nay; ghi rõ trong report |

## Quyết định đã chốt (2026-11-29)

| # | Câu hỏi | Quyết định |
|---|---|---|
| 1 | Phạm vi đợt này | Chỉ I1 (`/add`), chạy thử rồi mới tiếp |
| 2 | Khi nào planner hỏi và xác nhận | Luôn cho xem examples một lần trước khi approve; chỉ hỏi thêm khi câu trả lời làm đổi expected hoặc phạm vi |
| 3 | `confirmed_by: user` | Chỉ khi người dùng trả lời câu hỏi về đúng example đó hoặc xác nhận riêng; approve gộp vẫn là `planner` |
| 4 | Chặn agent ghi `GOAL.md` | Script kiểm và hoàn lại cuối phiên |
| 5 | Greenfield | Initializer chỉ viết `init.sh` (exit 0 khi chưa có gì); coder dựng qua feature nền tảng |
| 6 | Brownfield | Baseline cho luồng chính và API công khai, khoảng 5-15 feature; còn lại ghi `survey.md` |
| 7 | Vòng `needs_revision` | Lặp trong cùng phiên, tối đa 2 vòng; sửa cả `/run` và runner headless |
| 8 | Ai duyệt contract | Prompt tester ở chế độ review, tên bước và model cấu hình riêng |
| 9 | Duyệt tay | Chưa; chỉ qua `needs_human` |

Mặc định kỹ thuật: contract không chờ contract của feature trong `depends_on`; `needs_human` dùng chung `ask`, thêm nhãn `stage: contract`.

## Ghi chú từ code (cho C2)

- Bước pipeline định danh bằng `name` (không có thì `agent`). Hai bước cùng `coder` hoặc `tester` phải có `name` riêng; cấu hình mẫu ở trên cần thêm.
- Tester guard và `cmd_verify` bật theo tên bước `tester`. Bước duyệt contract cần guard riêng.
- Runner chạy mỗi bước một lần mỗi phiên; vòng lặp trong phiên phải thêm ở cả `/run` và `harness-run.sh`.
- Contract lưu file riêng không ảnh hưởng spec lock, nhưng agent ghi được vào `.harness/` nên gate phải tự kiểm hash.
