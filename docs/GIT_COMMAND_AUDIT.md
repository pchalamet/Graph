**Đối chiếu lệnh Git và cơ hội trực quan hóa trong Graph**

Ngày khảo sát: 2026-12-18. Mã nguồn: `d17ceb33d606`, nhánh `master`. Git chạy thử: `/usr/bin/git`, `2.54.0 (Apple Git-157)`.

Cập nhật triển khai 2026-12-19: M1 bổ sung Merge Preview (`merge-tree`), Review Merge Resolution (`show --remerge-diff`) và review `AUTO_MERGE`. Các bảng dưới giữ nguyên baseline khảo sát để đối chiếu; ba workflow này đã chuyển sang triển khai native. Xem [hướng dẫn và báo cáo kiểm chứng](GIT_VISUAL_WORKFLOWS.md). Range-diff, bisect và các packet M3/M4 còn trong roadmap.

**Kết luận**

Graph đã có phần lớn thao tác Git hằng ngày. Hướng mở rộng phù hợp nhất là **Merge Preview** bằng `git merge-tree`, **Review Merge Resolution** bằng `git show --remerge-diff`, **Compare Patch Series** bằng `git range-diff`, và **Find Regression** bằng `git bisect`. Bốn tính năng này giúp người dùng hiểu kết quả, quan hệ hoặc tiến trình mà đầu ra CLI khó thể hiện.

Các khoảng trống thực dụng khác: restore file từ commit cũ; annotated/signed tags; tìm nội dung tại một revision; giải thích ignore rules; sparse checkout; notes; export archive/bundle. Mức độ trực quan hóa cần khác nhau: có tính năng nên dùng graph, có tính năng chỉ cần file tree, diff hoặc hộp thoại.

**Phạm vi và cách đánh giá**

- Đọc README, kiến trúc, Git API, model và các menu/action của History, Sidebar, Changes, Merge, Rebase, Reflog, Diff, Repository.
- Đối chiếu [Git command reference][git-reference] và tài liệu chính thức từng lệnh. Những khác biệt phiên bản quan trọng được kiểm tra thêm ở tài liệu Git 2.38, 2.39 và 2.54.
- Chạy thí nghiệm trong repository tạm, cấu hình Git riêng; xóa fixture sau khi chạy. Không thực hiện merge/rebase/bisect trên checkout Graph.
- “Chưa có” nghĩa là chưa thấy workflow/API chuyên biệt trong mã nguồn ứng dụng đã khảo sát. Việc mở terminal và tự chạy lệnh không tính là hỗ trợ native. Đây là khảo sát tĩnh cộng thí nghiệm CLI, chưa phải kiểm thử giao diện đang chạy.
- Đánh giá theo **khả năng người dùng**, không đếm tên lệnh. Ví dụ Graph dùng `checkout` để chuyển branch và discard, `reset` để unstage, `log -g` để đọc reflog; thiếu chuỗi `switch`, `restore` hoặc `reflog` trong subprocess không chứng minh thiếu tính năng.
- Không tính tỷ lệ “hỗ trợ bao nhiêu % Git”: lệnh plumbing và nhiều flag không cần có giao diện riêng.

**Những khả năng đã có — tránh đưa lại vào backlog**

| Nhóm | Khả năng hiện có | Bằng chứng mã nguồn |
|---|---|---|
| Khởi tạo | `init -b`, clone, clone kèm submodule, tiến trình và hủy clone | [GitRepository:35][clone] |
| Working copy | Status; stage/unstage file; stage/unstage/discard hunk và line; commit/amend | [GitRepository:914][staging] |
| Lịch sử | Commit DAG; lọc branch; tìm message, author, path, ngày; full-history `log -S` và `-G` | [HistorySearch][history-search], [search API][search-api] |
| So sánh | Working tree/index/commit; hai commit/branch; two-dot và three-dot; merge base; file history theo rename | [GitRepository:385][compare-api], [CompareViewModel][compare-model] |
| Branch | Tạo, checkout local/remote/detached, rename, delete; di chuyển ref; batch actions; ahead/behind | [GitRepository:1006][branches], [batch API][batch], [Sidebar counters][sidebar-counts] |
| Merge | Merge vào branch hiện tại; fast-forward/no-fast-forward trong API và thao tác kéo thả; abort; giải quyết conflict ba chiều | [merge API][merge-api], [drag actions][drag-actions], [MergeSession][merge-session] |
| Rebase | Rebase thường, `--onto`, interactive/root; reorder, pick, reword, squash, fixup, drop, autostash; continue/skip/abort | [rebase API][rebase-api], [InteractiveRebasePlan][rebase-plan], [RebaseOntoSheet][rebase-onto] |
| Commit actions | Cherry-pick/revert một commit; reset soft/mixed/hard; undo commit và một số Git actions | [GitRepository:1236][commit-actions], [History context menu][history-menu] |
| Remote | Fetch/prune, pull merge/rebase/ff-only, push/set-upstream, force-with-lease; quản lý remote, auth, tiến trình và hủy | [remote API][remote-api], [Repository menu][repository-menu] |
| Stash | Push/pop/apply/drop; message, untracked, keep-index, staged-only, chọn paths; batch drop | [StashOptions][stash], [batch API][batch] |
| Reflog và khôi phục | Timeline reflog, commit không còn được ref trỏ tới, tạo lại branch, phục hồi dropped stash, reset | [reflog API][reflog-api], [ReflogView][reflog-view] |
| Worktree | List/add/remove/lock/unlock/prune; branch mới, branch có sẵn, detached | [worktree API][worktrees] |
| Submodule | List/status lồng nhau; add/update/init/sync; sửa URL/branch; deinit/remove; gitlink diff | [submodule API][submodules] |
| Blame | `blame --porcelain -M -C`, ignore whitespace, commit popover | [blame API][blame] |
| Patch | `format-patch`, export series, copy diff, `am --3way`, `apply --3way --index`, tiếp tục khi conflict | [patch API][patch], [Patch actions][patch-actions] |

Graph có giao diện diff/merge riêng. Không cần thêm nút mang tên `git difftool` hoặc `git mergetool` để đạt khả năng tương đương; tích hợp Graph thành external tool cho Git CLI là một hướng mở rộng riêng.

**Các lệnh chưa có workflow native chuyên biệt**

| Lệnh / nhóm lệnh | Khoảng trống | Cách thể hiện phù hợp | Ưu tiên đề xuất |
|---|---|---|---|
| [`merge-tree --write-tree`][git-merge-tree] | Chưa tính và xem kết quả trước khi merge thật | Topology dự kiến, cây file, conflict list, Ours / Result / Theirs và Base | Rất cao |
| [`range-diff`][git-range-diff] | Chưa so hai phiên bản của một chuỗi commit | Hai cột commit nối cặp, trạng thái unchanged/modified/added/dropped, diff giữa patch | Cao |
| [`bisect`][git-bisect] | Chưa có phiên tìm commit gây lỗi | Đánh dấu good/bad/skip/candidate trên DAG, hướng dẫn từng bước | Cao |
| [`grep`][git-grep] | Chưa tìm nội dung toàn bộ snapshot ở working tree/index/revision | Results tree theo file, line, mở nội dung tại revision | Vừa |
| [`sparse-checkout`][git-sparse] | Chưa chọn phạm vi working tree cho monorepo | Folder picker và trạng thái sparse theo worktree | Vừa |
| [`check-ignore -v`][git-check-ignore] | Chưa giải thích file bị ignore bởi rule nào | File → nguồn rule → số dòng; mở/sửa rule | Vừa |
| [`notes`][git-notes] | Chưa thêm/đọc ghi chú gắn với commit | Inspector và badge; notes ref rõ ràng | Vừa |
| [`cherry`][git-cherry] | Chưa nhận biết patch tương đương dù khác commit ID | Overlay “đã có patch tương đương ở upstream” khi compare/backport | Vừa |
| [`archive`][git-archive] | Chưa export snapshot thành ZIP/TAR | Chọn revision, file tree, save dialog | Vừa |
| [`shortlog`][git-shortlog], [`describe`][git-describe] | Chưa có tổng hợp contributor/release và tên revision dễ đọc | Bảng thống kê, release summary, nhãn revision | Thấp |
| [`fsck`][git-fsck], [`count-objects`][git-count], [`maintenance`][git-maintenance], [`gc`][git-gc] | Chưa có chẩn đoán và điều khiển bảo trì repo | Health panel, số liệu storage, danh sách object có vấn đề | Thấp |

Các hàng này dựa trên việc tìm invocation/model/action tương ứng trong `Graph/` và `GraphCLI/`, sau đó đối chiếu với các API/menu ở bảng trên. Đặc biệt, tìm lịch sử bằng `log -S/-G` hiện có khác với tìm nội dung snapshot bằng `git grep`.

`rerere` chưa có UI quản lý resolution đã ghi, trạng thái hoặc thao tác forget. Git vẫn có thể tự chạy nó trong merge/rebase nếu cấu hình của người dùng đã bật. Cơ hội: hiển thị resolution được tái sử dụng và diff để review. Nguồn: [git-rerere][git-rerere]. Tương tự, thiếu màn hình maintenance không có nghĩa Git không tự bảo trì khi chạy các lệnh hiện có.

**Những nhóm đã hỗ trợ nhưng còn thiếu chế độ đáng giá**

| Nhóm | Đã có | Phần còn thiếu được xác nhận trong API/UI khảo sát |
|---|---|---|
| Merge | Merge thật và resolver | `--squash`, `--no-commit`; xem trước kết quả. Interactive-rebase squash hiện có phục vụ thao tác khác. |
| Merge review | Diff so với first parent; Compare có thể so hai commit tùy chọn | [`show --remerge-diff`][git-show], parent selector ngay trong merge inspector; `diff AUTO_MERGE` trong lúc resolve. [Loader hiện tại][commit-files] dùng `--first-parent`. |
| Rebase | Interactive actions và `--onto` | UI edit/split commit, exec do người dùng cấu hình, `--autosquash`, `--rebase-merges`. [Plan validator][rebase-validation] hiện từ chối range chứa merge commit; [Git][git-rebase] có chế độ giữ topology merge. |
| Fixup | Action fixup trong rebase | Tạo [`commit --fixup=<target>`][git-commit] từ Changes và tự sắp lại bằng autosquash. |
| Restore | Discard về index, unstage | [`restore --source=<revision>`][git-restore] cho file/hunk từ History hoặc Compare; chọn ghi vào working tree/index. |
| Quản lý file | Nhận diện/stage rename và deletion; dùng `rm` khi resolve hoặc gỡ submodule | Chưa có action rename/move bằng [`mv`][git-mv], stop tracking bằng [`rm --cached`][git-rm], hoặc thêm rule ignore từ file. Việc [ignore][git-ignore] khác với ngừng track file đã được commit. |
| Tag và chữ ký | Tạo/list/push/delete tag | Chọn annotated/signed tag, message và verification UI. [`createTag`][tags] chỉ truyền `tag name sha`, không truyền `-a/-s/-m`; cấu hình Git vẫn có thể ảnh hưởng hành vi thực tế. Nguồn: [git-tag][git-tag], [verify-commit][git-verify]. |
| Cherry-pick/revert | Một SHA mỗi action | Chọn range/nhiều commit theo thứ tự, mainline parent cho merge commit, no-commit; `-x` cho backport. Xem [API hiện tại][commit-actions] và [git-cherry-pick][git-pick]. |
| Worktree | Add/remove/lock/prune | [`worktree move/repair`][git-worktree], tạo worktree kèm sparse selection. |
| Clone | Clone thường và recursive submodules | UI [shallow/partial/sparse clone][git-clone] (`--depth`, `--filter`, `--sparse`); [clone arguments hiện tại][clone] chưa có. |
| Clean | Discard xóa file untracked được chọn qua FileManager | Chưa có workflow [`clean -n/-d/-X/-x`][git-clean] để xem phạm vi và dọn untracked/ignored theo lựa chọn. Đây là mở rộng khả năng hiện có. |
| Bundle | Clone nhận URL/path tổng quát | Chưa có create/verify/list-heads UI cho [`bundle`][git-bundle]. Clone từ bundle có thể đi qua API clone hiện tại; chưa kiểm thử đường dẫn đó trong đợt khảo sát này. |
| Repository tree | Cây **file thay đổi** của commit; `ls-tree` để đọc gitlink | Chưa có browser **toàn bộ snapshot** ở revision bất kỳ bằng [`ls-tree`][git-ls-tree]. Xem [CommitFileTree][file-tree] và [gitlink loader][gitlink]. |

Commit signing theo cấu hình Git đã được README nêu là hỗ trợ. Khoảng trống ở đây là UI cấu hình/kiểm chứng chữ ký, không phải kết luận Graph không tạo được signed commit.

Các lệnh server/email/SCM khác như `daemon`, `http-backend`, `send-email`, `imap-send`, `svn`, `fast-import` chưa có workflow chuyên biệt và không nên ưu tiên cho định vị Git desktop hiện tại. Plumbing như `hash-object`, `commit-tree`, `update-ref` nên phục vụ tính năng, không cần trở thành menu một-một. Nguồn phân loại: [Git reference][git-reference].

**Những trực quan hóa đáng làm nhất**

S/M/L là ước lượng độ phức tạp tương đối sau khi đọc kiến trúc, chưa phải ước lượng lịch triển khai.

| Tính năng | Dữ liệu Git | Giá trị trực quan | Độ phức tạp |
|---|---|---|---|
| Merge Preview | `merge-tree`, `merge-base`, tree/blob reads | Thấy trước kết quả và vị trí conflict; phân biệt fast-forward với merge commit | M–L |
| Review Merge Resolution | `show --remerge-diff` | Thấy khác biệt giữa kết quả Git tái merge và merge commit đã lưu | M |
| Compare Patch Series | `range-diff` | Theo dõi commit qua rebase/reword/reorder dù SHA đổi | M–L |
| Find Regression | `bisect`, `rev-list --bisect-all` | Thu hẹp tập ứng viên trên DAG và giữ tiến trình tìm lỗi | L |
| Branch relationship | `merge-base --all`, log/rev-list hai phía, `cherry` | Tô phần chung/riêng và patch tương đương; mở rộng counters/Compare đã có | M |
| Line/function history | `log -L` | Timeline thay đổi của đoạn code được chọn; mở từ blame/diff | M |
| Snapshot browser + restore | `ls-tree`, `show`, `restore --source` | Xem toàn bộ cây ở commit cũ rồi phục hồi file có chọn lọc | M |
| Sparse working tree | `sparse-checkout list/set/add/disable` | Chọn thư mục nào hiện diện trong từng worktree | M–L |
| Ignore explanation | `check-ignore -v -z --stdin` | Giải thích ngay vì sao file không hiện trong Changes | S–M |
| Repository health | `fsck`, `count-objects -v` | Object lỗi/unreachable và storage; graph phục hồi khi có commit còn đọc được | M |

`log -L` theo dõi range/function theo quy tắc Git, không cung cấp phân tích ngữ nghĩa như language server. Nguồn: [git-log][git-log]. Với branch relationship, cần hỗ trợ nhiều merge base; không giả định luôn có một điểm phân nhánh duy nhất. Nguồn: [git-merge-base][git-merge-base].

**Merge Preview: đề xuất cụ thể**

Điểm vào phù hợp: menu branch “Preview Merge into Current…” cạnh action merge; sau đó có thể dùng cùng preview cho thao tác kéo branch vào branch. Các điểm tích hợp hiện tại: [History branch menu][branch-menu], [drag action model][drag-actions].

```text
main tip ──────┐
              ├── merge-tree ──→ result TREE + conflict metadata
feature tip ──┘                         │
                           ┌───────────┴────────────┐
                           │ Files / Conflicts      │
                           │ Ours | Result | Theirs │
                           │ Base comparison        │
                           └────────────────────────┘
```

Result ở đây là tree object; chưa có merge commit hay SHA commit mới. Phần graph có thể vẽ node dự kiến với nhãn preview, hoặc mũi tên dịch branch khi fast-forward.

Luồng kỹ thuật đề xuất:

1. Resolve hai đầu vào thành commit OID. Kiểm tra quan hệ tổ tiên để phân loại up-to-date, fast-forward, diverged; kết hợp chế độ merge người dùng chọn. Để `merge-tree` tự tìm merge bases; không ép một base rồi bỏ qua trường hợp nhiều base.
2. Chạy `git merge-tree --write-tree -z --messages <oursOID> <theirsOID>`. Thu cả `status`, stdout bytes và stderr. `0` là clean, `1` là conflict có kết quả, lỗi khác là không có preview hợp lệ. Thí nghiệm bên dưới đã xác nhận phân biệt này.
3. Decode NUL records thành result tree, stage entries và diagnostic records có nhiều paths. Giữ diagnostics riêng với danh sách file: binary có thể sinh nhiều diagnostics cho một path, rename/delete có thể liên quan nhiều paths.
4. Tạo danh sách thay đổi bằng diff từ ours tree đến result tree. Đọc blob kết quả và OID các stage khi mở file; dùng nội dung merge Git đã tạo. Kết quả text có marker có thể dùng parser/layout hiện có. Conflict rename, binary, mode, directory/file, submodule cần hiển thị theo loại, không chỉ dò marker.
5. Tạo model preview riêng trong `Core/Merge` và feature-local state; tái sử dụng diff/merge rendering. [MergeLoader hiện tại][merge-loader] đọc index và working tree, còn [MergeResolverModel][merge-model] lấy paths từ `store.status.conflicted`, nên không thể dùng trực tiếp cho preview chưa merge.
6. Bản đầu cho xem trước; nút Merge chạy workflow merge hiện có. Trước khi thực hiện, kiểm tra refs và trạng thái mới nhất, tính lại preview khi đầu vào/cấu hình đổi. Resolver hiện có tiếp quản nếu merge thật dừng ở conflict.

Các chi tiết cần xử lý khi tích hợp:

- [GitRunner][git-runner] có `allowedExitCodes`, nhưng đường thành công chỉ trả stdout/Data. Nếu đơn giản cho phép `[0, 1]`, caller mất trạng thái clean/conflict; cần API trả kết quả có exit status. Không suy ra clean chỉ vì stage list rỗng. Quy tắc này được Git ghi rõ trong [merge-tree manual][git-merge-tree].
- Giữ đường đọc bytes và NUL; tên file có tab/newline phải tách ở delimiter của metadata, không split toàn bộ output theo dòng. Fixture có tên file chứa newline đã đọc đúng. OID phải nhận cả SHA-1 và SHA-256.
- Preview chỉ xét hai committed tips. Nó không đánh giá nội dung chưa commit, khả năng checkout đè local changes, hooks, hay kết quả build/test. Cùng hai tips nhưng strategy/options/config khác có thể cho hành vi khác. V1 nên bám merge hai nhánh theo mặc định hiện tại; strategy khác cần capability tương ứng.
- Không ghép `commit-tree`/`update-ref` để biến preview thành merge ngay trong v1; nên giữ đường thực thi Git merge hiện tại và các hành vi hook/signing của nó.
- Tài liệu 2.38 đã có modern `--write-tree`, nhưng phần messages còn free-form. Tài liệu 2.39 mô tả diagnostic records có paths/type dưới `-z`. Đề xuất baseline **Git ≥ 2.39 cho UI conflict có cấu trúc**, probe theo executable thực tế; Git 2.38 có thể dùng fallback tree/stages và raw messages. Nguồn: [2.38 manual][merge-tree-238], [2.39 manual][merge-tree-239], [2.38 release notes][release-238].
- Graph ưu tiên `/usr/bin/git` trước Homebrew trong [gitPath][git-path]. Có Git Homebrew mới không đảm bảo app đang dùng nó. Cần kiểm tra capability của đúng binary; chưa chạy runtime trên Git 2.38/2.39 trong khảo sát này.
- Giới hạn số preview đồng thời, hủy tác vụ cũ khi đổi branch, tải blob khi cần. Không cache tree tạm vô thời hạn: preview có thể ghi object không được ref giữ; khả năng tồn tại của object cần được kiểm tra khi mở lại.

**Range-diff: bổ sung cho Compare hiện tại**

Compare hiện tại so hai endpoint hoặc merge-base với target. `range-diff` so **hai chuỗi patch**; không thể thay bằng `diff A B` hoặc đối chiếu SHA. Git ghép cặp theo độ giống của metadata/message/patch, vì vậy kết quả là heuristic. Output không được cam kết ổn định cho máy đọc. Merge commits mặc định bị bỏ qua; có thể chọn chế độ diff merge ở các Git hỗ trợ. Nguồn: [git-range-diff][git-range-diff].

Đề xuất hai cột old/new; đường nối cặp commit; `=` giữ patch, `!` có thay đổi, `<` chỉ ở chuỗi cũ, `>` chỉ ở chuỗi mới. Chọn một cặp mở patch comparison. Fixture đã xác nhận đủ bốn trạng thái và một patch giữ nguyên dù đổi vị trí/SHA. Fixture đổi toàn bộ patch một dòng được Git phân loại drop/add: UI phải phản ánh kết quả này, không hứa luôn nối đúng “cùng một commit”.

Bản đầu có thể hiển thị output có định dạng và cho mở các commit liên quan. Muốn mapping native cần adapter được kiểm thử theo phiên bản và fallback raw output; nested diff cần model riêng. Patch-ID hỗ trợ nhận diện patch không đổi, không thay được toàn bộ thuật toán ghép patch đã sửa. Nên lưu rõ old/new ranges trước/sau rebase, tránh dựa mãi vào một reflog selector có thể thay đổi.

**Remerge-diff: review một merge đã xảy ra**

Thêm lựa chọn “Resolution Changes” khi chọn merge commit hai parent. Git tái merge hai parent rồi so tree tạm với commit đã lưu; nhờ đó có thể thấy phần chỉnh sửa trong kết quả merge. Output và tương tác option cũng có thể đổi theo Git version. Nguồn: [git-show][git-show].

Đây không phải bản ghi chính xác toàn bộ thao tác người dùng khi merge trong quá khứ: môi trường và merge machinery có thể đã khác. Tái sử dụng viewer nhưng cần hỗ trợ metadata `remerge ...` và fallback. Trong merge đang diễn ra, có thể thêm “Changes Made While Resolving” dựa trên `git diff AUTO_MERGE` khi ref tồn tại. Nguồn: [git-diff][git-diff]. Fixture đã xác nhận cả hai cách làm nổi bật dòng resolve thủ công.

**Bisect: trực quan hóa một phiên làm việc**

Chọn known-good và known-bad, đánh dấu các tập commit trên DAG, đưa candidate hiện tại vào diff/inspector; cung cấp Good / Bad / Skip / Finish. Git quyết định bước tiếp theo trên lịch sử đầy đủ, thay vì ứng dụng tự chia đôi danh sách commit đang tải. Skip có thể để lại nhiều ứng viên; UI phải thể hiện sự chưa chắc chắn đó. Nguồn: [git-bisect][git-bisect].

Graph có nền tảng worktree để cô lập checkout dùng build/test. `--no-checkout` chỉ đổi `BISECT_HEAD`, không materialize revision ứng viên cho build; phù hợp chế độ đọc object. Cần session state và khôi phục sau khi mở app lại. [currentOperation][operation-state] hiện chỉ nhận merge/rebase/cherry-pick/revert/am, chưa nhận bisect. Lab đã xác nhận `--no-checkout` giữ working checkout, vẫn tạo metadata/refs bisect, và reset dọn phiên.

**Kết quả thí nghiệm CLI**

Mỗi fixture merge đều có cả staged và unstaged local edits trước khi preview. So sánh HEAD, toàn bộ refs, bytes của index và nội dung file trước/sau. Các fixture được tạo riêng, không dùng hooks/cấu hình cá nhân.

| Tình huống | Exit | Object mới trong fixture | HEAD/refs/index/files giữ nguyên |
|---|---:|---:|---|
| Hai nhánh sửa độc lập, merge sạch | 0 | 1 | Có |
| Text conflict, tên file chứa space và newline | 1 | 2 | Có |
| Rename/delete | 1 | 0 | Có |
| Binary conflict | 1 | 0 | Có |
| Add/add | 1 | 2 | Có |
| Fast-forward | 0 | 0 | Có |
| Up-to-date | 0 | 0 | Có |
| Unrelated histories, không bật override | 128 | 0 | Có |
| Text conflict trong repo SHA-256 | 1 | 2 | Có |

Các con số object là quan sát của fixture, không phải giá trị bảo đảm cho repo khác. Text conflict có stage 1/2/3 và blob kết quả chứa marker; add/add thiếu stage 1; rename/delete có diagnostic gồm hai paths; binary có nhiều diagnostics cùng path. SHA-256 trả OID 64 ký tự. Đây là lý do nên dùng model có stage tùy chọn và diagnostics nhiều-nhiều.

Thí nghiệm bổ sung:

- `range-diff`: nhận diện patch giữ nguyên qua reorder/SHA mới; nhận diện patch sửa nhẹ bằng `!`; có added/dropped; thay toàn bộ patch nhỏ có thể thành drop/add.
- `show --remerge-diff`: chỉ ra dòng `+manual resolution` so với kết quả tái merge có marker.
- `diff AUTO_MERGE`: trong merge thật đang conflict, chỉ ra phần sửa để resolve.
- `bisect start --no-checkout`: giữ HEAD/index/files, tạo `BISECT_HEAD`, liệt kê 8 ứng viên ở fixture; `bisect reset` trả snapshot refs về ban đầu.

**Thứ tự triển khai đề xuất**

1. **Merge Preview**, kèm xử lý execution result/capability và nguồn dữ liệu preview độc lập với index. Có thể làm **Review Merge Resolution** như một tính năng nhỏ cùng đợt, nhưng cần adapter output riêng.
2. **Range-diff** cho review sau rebase; tiếp đến **Bisect** nếu ưu tiên debugging. Range-diff cần giải quyết định dạng không ổn định; Bisect cần session lifecycle và checkout phục vụ test.
3. Bổ sung thao tác hằng ngày: restore từ revision, annotated/signed tags và verification, ignore explanation, snapshot browser. Sau đó sparse checkout/rerere/notes theo nhu cầu người dùng; health/statistics/archive/bundle ở đợt sau.

**Giới hạn còn cần xác minh khi triển khai**

Chưa đo latency/memory trên monorepo; chưa kiểm thử runtime với Git cũ; chưa chạy UI; chưa có fixture riêng cho directory rename/file-directory/submodule conflict, nhiều merge bases, custom merge drivers hay hooks. Cần các kiểm chứng này trước khi khẳng định preview tương đương mọi tình huống merge thực tế. Không thay đổi mã ứng dụng trong đợt khảo sát này.

[git-reference]: https://git-scm.com/docs/git
[git-merge-tree]: https://git-scm.com/docs/git-merge-tree
[git-range-diff]: https://git-scm.com/docs/git-range-diff
[git-bisect]: https://git-scm.com/docs/git-bisect
[git-show]: https://git-scm.com/docs/git-show
[git-diff]: https://git-scm.com/docs/git-diff
[git-log]: https://git-scm.com/docs/git-log
[git-merge-base]: https://git-scm.com/docs/git-merge-base
[git-grep]: https://git-scm.com/docs/git-grep
[git-sparse]: https://git-scm.com/docs/git-sparse-checkout
[git-check-ignore]: https://git-scm.com/docs/git-check-ignore
[git-notes]: https://git-scm.com/docs/git-notes
[git-cherry]: https://git-scm.com/docs/git-cherry
[git-archive]: https://git-scm.com/docs/git-archive
[git-shortlog]: https://git-scm.com/docs/git-shortlog
[git-describe]: https://git-scm.com/docs/git-describe
[git-fsck]: https://git-scm.com/docs/git-fsck
[git-count]: https://git-scm.com/docs/git-count-objects
[git-maintenance]: https://git-scm.com/docs/git-maintenance
[git-gc]: https://git-scm.com/docs/git-gc
[git-mv]: https://git-scm.com/docs/git-mv
[git-rm]: https://git-scm.com/docs/git-rm
[git-ignore]: https://git-scm.com/docs/gitignore
[git-rerere]: https://git-scm.com/docs/git-rerere
[git-rebase]: https://git-scm.com/docs/git-rebase
[git-restore]: https://git-scm.com/docs/git-restore
[git-tag]: https://git-scm.com/docs/git-tag
[git-verify]: https://git-scm.com/docs/git-verify-commit
[git-pick]: https://git-scm.com/docs/git-cherry-pick
[git-worktree]: https://git-scm.com/docs/git-worktree
[git-commit]: https://git-scm.com/docs/git-commit
[git-clone]: https://git-scm.com/docs/git-clone
[git-clean]: https://git-scm.com/docs/git-clean
[git-bundle]: https://git-scm.com/docs/git-bundle
[git-ls-tree]: https://git-scm.com/docs/git-ls-tree
[merge-tree-238]: https://github.com/git/git/blob/v2.38.0/Documentation/git-merge-tree.txt
[merge-tree-239]: https://github.com/git/git/blob/v2.39.0/Documentation/git-merge-tree.txt
[release-238]: https://github.com/git/git/blob/v2.38.0/Documentation/RelNotes/2.38.0.txt
[clone]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:35
[staging]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:914
[history-search]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/HistorySearch.swift:4
[search-api]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository+Search.swift:5
[compare-api]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:385
[compare-model]: /Users/duongductrong/Developer/Graph/Graph/Features/Compare/CompareViewModel.swift:7
[branches]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:1006
[batch]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository+Batch.swift:5
[sidebar-counts]: /Users/duongductrong/Developer/Graph/Graph/Features/Sidebar/SidebarView.swift:1697
[merge-api]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:1203
[drag-actions]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/DropActions.swift:1
[merge-session]: /Users/duongductrong/Developer/Graph/Graph/Core/Merge/MergeSession.swift:1
[rebase-api]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:1192
[rebase-plan]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/InteractiveRebasePlan.swift:4
[rebase-onto]: /Users/duongductrong/Developer/Graph/Graph/Features/Rebase/RebaseOntoSheet.swift:4
[commit-actions]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:1236
[history-menu]: /Users/duongductrong/Developer/Graph/Graph/Features/History/CommitGraphTableView.swift:1101
[remote-api]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:1082
[repository-menu]: /Users/duongductrong/Developer/Graph/Graph/App/RepositoryCommands.swift:45
[stash]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:1398
[reflog-api]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository+Reflog.swift:5
[reflog-view]: /Users/duongductrong/Developer/Graph/Graph/Features/Reflog/ReflogView.swift:1
[worktrees]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository+Worktrees.swift:5
[submodules]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository+Submodules.swift:38
[blame]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository+Blame.swift:6
[patch]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository+Patch.swift:36
[patch-actions]: /Users/duongductrong/Developer/Graph/Graph/Features/Repository/RepositoryStore+Patch.swift:20
[commit-files]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:367
[rebase-validation]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/InteractiveRebasePlan.swift:136
[tags]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:1039
[file-tree]: /Users/duongductrong/Developer/Graph/Graph/Features/History/CommitFileTree.swift:70
[gitlink]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository+Submodules.swift:373
[branch-menu]: /Users/duongductrong/Developer/Graph/Graph/Features/History/CommitGraphTableView.swift:1056
[merge-loader]: /Users/duongductrong/Developer/Graph/Graph/Core/Merge/MergeSession.swift:64
[merge-model]: /Users/duongductrong/Developer/Graph/Graph/Features/Merge/MergeResolverModel.swift:18
[git-runner]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRunner.swift:157
[git-path]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRunner.swift:102
[operation-state]: /Users/duongductrong/Developer/Graph/Graph/Core/Git/GitRepository.swift:1263
