# Nhập đề Word — đề Olympic TPHCM 2024-2025 (ĐÃ SỬA 30/11/2026, chờ commit)

**Kết quả:** `olp.docx` → 7 phần, 110 mục (79 câu), báo "No answer key found"; tên đề lấy từ tiêu đề Sở; bỏ bảng cấu trúc và bản đề thứ hai. 3 đề mốc cho JSON **y hệt** trước khi sửa (b2 39/40, dec 59/70, oct 74 mục đủ đáp án). Đã kiểm trong trình duyệt ở 390 px: bảng "What was recognised" + 14 trang làm bài.
**Giới hạn còn lại:** đề có đáp án mà số câu đánh lại từ 1 ở mỗi phần thì phần ghép đáp án theo số vẫn lấy câu đầu tiên trùng số (chưa ghép theo từng phần); bảng xem trước ghi "Gap fill 1 q." thay vì số ô.

Cập nhật 30/11/2026. Đọc `CLAUDE.md` trước (mục Import from Word, rpcSW, classes, flashcards…).

## Trạng thái repo
- Repo: `C:\Users\Admin\Downloads\ca2728exam` (GitHub `buibaonguyen120-max/ca2728exam`, nhánh `main`, đã push tới `f5ec472`).
- Git: `C:\Program Files\Git\cmd\git.exe` (không có trong PATH; Git Bash dùng được). Push đã có đăng nhập lưu sẵn.
- `index.html` dùng xuống dòng CRLF: sửa bằng script Node có dò `\r\n` (mẫu tìm đổi `\n` → `\r\n`), hoặc công cụ Edit. Heredoc Bash dài có backtick hay hỏng → ghi script ra file rồi chạy Node.
- Không có Python. Kiểm giao diện bằng trình duyệt trong app + server tĩnh + bộ giả lập (xem dưới).

## Công cụ làm việc (thư mục tạm của phiên trước — chép lại nếu mất)
`C:\Users\Admin\AppData\Local\Temp\claude\963be44720f41d45\3f4bf4c5-afe8-45b6-bead-84bcb5550cd6\scratchpad\`
- `tools/docx-import.js` — **nguồn chính của bộ tách** (module `DX`: `read`, `parse`, `lines`, `unzip`). Sửa ở đây.
- `tools/embed-docx.js index.html tools/docx-import.js` — thay khối `<style id="docx-css">` + `<script id="docx-js">` trong `index.html` (lần đầu thì móc vào `impRead`; lần sau chỉ thay khối). Ghép kèm `tools/docx-ui.js` (bảng xem trước) và `tools/docx.css`.
- `tools/run-import.js file.docx [--lines] [--json out.json]` — chạy bộ tách bằng Node; `--lines` in các dòng sau khi dựng số tự động/bảng.
- `tools/compare.js parsed.json handmade.json` — so từng câu với JSON làm tay.
- `serve.js <root> 5510` — server tĩnh; `/__mock.js` (bộ giả lập Supabase), `/__docx/<tên>.docx` (đề mẫu trong `docx/`).
- `docx/`: `dec.docx` (Progress Test tháng 12), `oct.docx` (tháng 10), `b2.docx` (B2+ 40 câu), `olp.docx` (Olympic TPHCM — đề đang lỗi), `olp.lines.txt` (dòng đã dựng).
- Trong repo: `node tools/docx-check.js [file.docx] [--json out.json]` chạy đúng mã bộ tách đang nằm trong `index.html`.

## Mốc không được làm hỏng (chạy lại sau mỗi lần sửa)
- B2+: 40 câu, đủ đáp án; giống `exams/B2plus_C1_Practice_Test_40Q.json` 39/40.
- Tháng 12: 70 mục / 100 điểm, đủ đáp án; giống `exams/CA2728_Progress_Test_December_2026_passage_fixed.json` **59/70** (11 mục còn lại khác do chính file Word: dấu ' thừa ở câu 59, đáp án chia từ 91–100 của bài khác).
- Tháng 10: 74 mục / 100 điểm, đủ đáp án (5 lỗi sai đúng vị trí, viết lại câu 91–100).

## Đề Olympic TPHCM (`olp.docx`) — vì sao sai (đã đọc file)
1. **Bảng "cấu trúc đề" ở đầu** (SECTION / PART / Type of questions / …) — phải bỏ qua, không phải đáp án hay câu hỏi.
2. **Cả đề lặp lại 2 lần**: bản 1 (hướng dẫn in đậm) kết thúc ở "THE END OF THE TEST", sau đó tiêu đề Sở + bản 2 (chữ thường) y hệt. → Dừng ở "THE END OF THE TEST" (hoặc phát hiện tiêu đề Sở lặp lại) và chỉ lấy một bản.
3. **Tiêu đề phần không có số La Mã**, chữ in hoa + "(N pts)": "LISTENING (15 pts) You will listen…", "USE OF ENGLISH (25 pts)", "WORD FORMS (40 pts)", "GUIDED CLOZE TEST (30 pts)", "READING COMPREHENSION (20 pts)", "OPEN CLOZE TEST (40 pts) Fill in…", "SENTENCE TRANSFORMATION (30 pts)". Hiện bị gộp vào câu hỏi trước.
4. **Số câu đánh lại từ 1 ở mỗi phần** (và PASSAGE A/B của Open cloze đều (1)–(10)). Ghép đáp án theo số phải theo từng phần. Đề này **không có đáp án** → chỉ cần báo "chưa có đáp án", không gán bừa.
5. Listening Part 1: **hai câu trên một dòng** "1. Flight number: ____   2. Destination: ____" → nên thành gap_fill (5 ô), không phải câu tự luận.
6. Listening Part 2 (6–10): câu hỏi trả lời ngắn → câu tự luận (sentence_transformation) là đúng.
7. Use of English 6–10: đoạn văn có (6)…(10) + **phương án dạng câu dài, mỗi phương án một dòng**: "6. A. …" rồi "B. …", "C. …", "D. …" (có khi B nằm cùng dòng, có khi xuống dòng không thụt) → phải là cloze MCQ 5 câu. Hiện thành câu tự luận / mcq lấy nhầm hướng dẫn làm đề.
8. Câu hướng dẫn giữa phần ("Choose the synonym…", "Choose the best utterance…") → mục con mới (đã có cơ chế, cần áp cả khi phần không có "Part N").
9. WORD FORMS: mục con "**A.** Fill in the blank…" và "**B.** Put the words…" — đang bị đọc nhầm là phương án A/B. Phần A: câu có "**(represent)**" chữ thường in đậm ở cuối → word_formation (từ gốc chữ thường). Phần B: hàng từ cho sẵn (2 dòng in đậm, cách bằng Tab) + đoạn văn (11)–(20) → word_formation theo đoạn văn (word_bank = các từ cho sẵn).
10. Câu có nhãn ngữ cảnh in đậm ("**On a poster:**", "**Caution:**", "**Two commentators are at a soccer match:**") + dòng hội thoại "- C1: … - C2: …" → giữ trong đề bài, không làm vỡ câu.
11. READING: đoạn văn có [I]–[IV] + 10 câu, phương án cùng dòng hoặc khác dòng (đã chạy được ở đề khác).
12. SENTENCE TRANSFORMATION: câu + "**(taken)**" + dòng "→ I, as well ___" (đã chạy được ở đề tháng 10).
13. Tên đề lấy từ tiêu đề Sở: "Olympic TPHCM 2024-2025 – Tiếng Anh khối 10" (hiện lấy tên file).

## Cách làm đề xuất
1. Sửa `tools/docx-import.js` theo từng điểm trên; sau mỗi điểm chạy `run-import.js` cho `olp.docx` và cả 3 đề mốc + `compare.js` (b2, dec) để chắc không lùi.
2. `embed-docx.js` cập nhật `index.html`; kiểm cú pháp (lệnh trong `CLAUDE.md`).
3. Kiểm trong trình duyệt: server 5510 + `/__mock.js`, gọi `imp()` rồi `impRead(new File([blob], tên))` với `/__docx/olp.docx`; xem bảng "What was recognised", danh sách câu; cho màn làm bài chạy bằng đề vừa tách (thay `get_paper` như phiên trước) ở 390 px.
4. Hỏi người dùng trước khi commit/push.

## Việc khác còn treo
- Kiểm `save_answer` / `submit_attempt` / `end_run` (người dùng cần dán định nghĩa từ Supabase; file 01–10 không có trong repo).
- Gợi ý tiếp theo đã nêu: phân tích câu hỏi sau khi thi (tỉ lệ đúng, phương án nhiễu, độ phân loại); import AI cho PDF/ảnh để sau.
- Chuyển Supabase sang Singapore: người dùng nói "chưa cần".
