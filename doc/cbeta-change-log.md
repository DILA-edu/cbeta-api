# Create CBETA Change Log

## 製作 change log

參考 lib/tasks/quarterly/section-change-log.rb

### 行首資訊格式 (2027.R1 起)

2027.R1 起行首資訊一律加底線 (`T02n0142ap0863c17` => `T02n0142a_p0863c17`)。
上一季是舊格式、本季是新格式時，`step_diff` 會把 `cbeta-normal-<q1>` 複製成
`cbeta-normal-<q1>-unified` 並轉成新格式，再與 `cbeta-normal-<q2>` 比對
(見 `Changelog#prepare_old_normal`)，同一行才不會被當成變更。
上一季的資料本身不改寫; 副本每次 diff 都重新產生。兩季格式相同時直接比對原資料夾。

## 匯入 RDB

設定 cb.yml
  changelog: '/Users/ray/Documents/Projects/CBETA/changelog'

be rake 'import:changelog[2025R2]'