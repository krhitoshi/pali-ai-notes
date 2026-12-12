# frozen_string_literal: true

# 対訳 md を静的 HTML としてビルドするスクリプト
# 使い方: bundle exec ruby scripts/build_site.rb
#
# - 対象は本体 + 註 (attha) + 復註 (tika) のみ. 派生ファイル (_check, _v1 など) は
#   ファイル名のホワイトリスト正規表現で除外する
# - ソース md は変更せず, 変換時にメモリ上で前処理する
#   - 先頭の frontmatter (source, generated, updated, models, context) は
#     本文から外し, ページ冒頭に原文リンク, 日付, モデル, 文脈の行として表示する.
#     分割生成の途中の対訳 (status: incomplete) には「未完」を添える.
#     セクションの一覧でも, 各対訳のモデル, 文脈, 作成日, 更新日を右に出す
#   - 対訳にはセクションの略号と番号 (MN 1, MNA 1, MNT 1 など) を H1 の先頭,
#     タブのタイトル, 前後リンクに出す (SECTIONS の abbrev と Page#label)
#   - Meta ブロックの除去
#   - 二重番号行 (例 "3. 107. Evaṃ...") の内側番号のピリオドをエスケープして
#     CommonMark の入れ子リスト解釈を防ぐ (issue #1)
# - 出力は public/ にソースと同じ階層でミラーし, リンクはすべて相対パス
#   (vinaya/mahavagga のような 2 階層のセクションもある)
# - notes/ の調査ノートは対訳とは別扱いで, 全ファイルを対象にし,
#   ノート間の相対 .md リンクを .html に張り替える
# - 対訳と調査ノートのページには, 見出しに id を付けて目次を置く. 調査ノートは
#   H2 / H3 の目次, 対訳は VRI 段落番号の目次 (長い段落を分けてあれば分割の
#   部分も 1 つずつ載せる). 広い画面では本文の左に固定し,
#   狭い画面では H1 の直後に折りたたんで置く
# - 対訳のページでは, 文 (パーリ文, 語釈行, 訳文) と文の間に薄い線を引く
# - 対訳のページでは, 語釈行 (`*` で始まる行のリスト) を文ごとに折りたためるように
#   <details> で包み, ページ全体をまとめて開閉するボタンを置く. 既定は開いた状態で,
#   ボタンで切り替えた状態はブラウザに保存し, ほかの対訳ページでも同じ状態で開く.
#   ボタンは広い画面では左の目次のすぐ下, 狭い画面では右下に固定する
# - ページ先頭の共通ヘッダとナビは, スクロールしても画面の上端に留める.
#   狭い画面ではナビの行だけを留める. 対訳のページでは, メタ情報の行と
#   タイトルの H1 もそのすぐ下に留める
# - 全ページの先頭に共通ヘッダ (サイト名, 対訳, 調査ノート, 用例集) を置く.
#   対訳のセクション一覧はルート直下の taiyaku.html で, トップページの「対訳」と同じ内容
# - 用例集 yorei/yorei.yaml はルート直下の yorei.html 1 ページにする.
#   用例の出力書式にないメタ情報 (見出し語, 補足, ファイル, 段落など) は折りたたむ
# - ルート直下にファビコン favicon.svg (見開きのノート) を書き出し, 全ページから参照する
# - public/ 配下は全消し再生成するが .gitkeep は残す

require "commonmarker"
require "cgi"
require "fileutils"
require "json"

ROOT = File.expand_path("..", __dir__)
OUT_DIR = File.join(ROOT, "public")
# 公開先の URL. ここを指すリンクはサイト内のリンクとして扱う
SITE_URL = "https://krhitoshi.github.io/pali-ai-notes/"
# サイト名. ヘッダとトップページの <title> に使う
SITE_TITLE = "パーリ仏典 多読用 AI ノート"
# 対訳のセクション一覧のページ (public/ ルート直下)
TAIYAKU_INDEX = "taiyaku.html"
# 用例集 (scripts/yorei.py --save が書き出す) と, それを 1 ページにした出力先
YOREI_STORE = File.join(ROOT, "yorei", "yorei.yaml")
YOREI_INDEX = "yorei.html"
# 原文 VRI XML の URL. 用例集の file (例 "s0202m.mul2") をつなげて使う
VRI_XML_BASE = "https://www.tipitaka.org/romn/cscd/"

# セクション定義. トップページと一覧の表示順もこの順.
# abbrev は対訳ページの H1 などに出す略号 (Page#label を参照)
# prefix は対訳ファイル名の接頭辞. notes: true のセクションは調査ノート
SECTIONS = [
  { dir: "vinaya/mahavagga", name: "律 大品 (Vinaya Mahāvagga)", prefix: "vin_mahavagga", abbrev: "Vin Mv" },
  { dir: "dn", name: "長部 (Dīghanikāya)", prefix: "dn", abbrev: "DN" },
  { dir: "mn", name: "中部 (Majjhimanikāya)", prefix: "mn", abbrev: "MN" },
  { dir: "sn", name: "相応部 (Saṃyuttanikāya)", prefix: "sn", abbrev: "SN" },
  { dir: "an", name: "増支部 (Aṅguttaranikāya)", prefix: "an", abbrev: "AN" },
  { dir: "dhammapada", name: "ダンマパダ (Dhammapada)", prefix: "dhp", abbrev: "Dhp" },
  { dir: "jataka", name: "ジャータカ (Jātaka)", prefix: "ja", abbrev: "Ja" },
  { dir: "patisambhidamagga", name: "無礙解道 (Paṭisambhidāmagga)", prefix: "patis", abbrev: "Paṭis" },
  { dir: "theragatha", name: "長老偈 (Theragāthā)", prefix: "th", abbrev: "Th" },
  { dir: "visuddhimagga", name: "清浄道論 (Visuddhimagga)", prefix: "vism", abbrev: "Vism" },
  { dir: "notes", name: "調査ノート", notes: true },
].freeze

PREFIX_RE = Regexp.union(SECTIONS.filter_map { |s| s[:prefix] })

# 本体 + 註 + 復註だけを通すホワイトリスト
# 数字以外の接尾辞 (_check, _opus, _v1 など) はここで弾かれる
TARGET_RE = /\A(#{PREFIX_RE})(_attha|_tika)?(_[\d-]+)+\z/

KIND_LABELS = { main: "本文", attha: "註", tika: "復註" }.freeze
# 略号 (Page#label) で註と復註に付ける文字
KIND_SUFFIXES = { main: "", attha: "A", tika: "T" }.freeze

# 生成メタデータの見出しテキスト. 全コーパスで "Meta" に統一済み
META_HEADING = "Meta"

# 欧文は OS 標準の欧文フォントで描画する (外部のフォントは読み込まない).
# ヒラギノ角ゴは ā は持つが ṃ ṅ ṭ ḍ ṇ ḷ を持たず, 文字ごとに別フォントへ
# フォールバックしてガタガタに見えるため, ダイアクリティカル付き文字を
# 揃って持つ欧文フォントを先に置く (macOS: SF / Helvetica Neue,
# Windows: Segoe UI, Android: Roboto). 和文は欧文フォントに含まれないので,
# 後続のヒラギノ / 游ゴシック / メイリオで描画される
FONT_FAMILY = %(-apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Noto Sans", "Helvetica Neue", Arial, ) +
              %("Hiragino Kaku Gothic ProN", "Hiragino Sans", "Yu Gothic", Meiryo, sans-serif)

CSS = <<~CSS
  html { background: #fdfcf7; }
  body {
    max-width: 46rem;
    margin: 0 auto;
    padding: 0 1rem 4rem;
    font-family: #{FONT_FAMILY};
    line-height: 1.8;
    color: #222;
    background: #fdfcf7;
  }
  h1, h2, h3 {
    font-family: #{FONT_FAMILY};
    line-height: 1.4;
  }
  h1 { font-size: 1.4rem; border-bottom: 2px solid #8a7b5c; padding-bottom: 0.3rem; }
  h2 { font-size: 1.15rem; border-bottom: 1px solid #ccc; padding-bottom: 0.2rem; }
  h3 { font-size: 1rem; }
  a { color: #1a5276; }
  /* 全ページ共通のヘッダ. 左にサイト名, 右に対訳と調査ノートへのリンク */
  header.site-header {
    display: flex;
    flex-wrap: wrap;
    align-items: baseline;
    justify-content: space-between;
    gap: 0.3rem 1rem;
    padding: 0.9rem 0 0.6rem;
    border-bottom: 1px solid #d8d0bd;
  }
  header.site-header a { text-decoration: none; }
  header.site-header a:hover { text-decoration: underline; }
  a.site-title { font-weight: bold; font-size: 1.05rem; color: #222; }
  nav.global-nav { display: flex; gap: 1.2rem; font-size: 0.95rem; }
  /* 今いる区分のリンク */
  nav.global-nav a.current { font-weight: bold; color: #222; }
  nav.site-nav {
    font-family: #{FONT_FAMILY};
    font-size: 0.9rem;
    background: #f4f1ea;
    padding: 0.5rem 0.8rem;
    margin: 1rem 0;
    border-radius: 4px;
  }
  nav.site-nav span.sep { color: #999; margin: 0 0.4rem; }
  /* ページ先頭の共通ヘッダとナビ (div.site-top) を, スクロールしても画面の上端に
     留める. 狭い画面では共通ヘッダが折り返して場所を取るので, ナビの行だけを
     留める (div.site-top の箱をなくして, ナビを body の直接の子として扱わせる).
     ページ末尾のナビは留めない.
     対訳のページでは, そのすぐ下にメタ情報の行 (p.page-meta-sticky) と
     タイトルの H1 (h1.page-title) も, ページの先頭と同じ順に重ねて留める.
     余白を margin で取ると留めたときに後ろの本文が透けるので, padding で取る.
     留めた部分の高さは SITE_TOP_SCRIPT が測り, ヘッダとナビの分を --site-top に,
     メタ情報の行まで含めた分を --title-top に, H1 まで含めた分を --sticky-top に
     入れる. 目次からのジャンプ先が留めた部分の下に隠れないように, その分だけ
     下げる */
  html { scroll-padding-top: calc(var(--sticky-top, 0px) + 0.5rem); }
  p.page-meta.page-meta-sticky {
    position: sticky;
    top: var(--site-top, 0px);
    z-index: 9;
    margin: 0;
    padding: 0.2rem 0 0.3rem;
    background: #fdfcf7;
  }
  h1.page-title {
    position: sticky;
    top: var(--title-top, 0px);
    z-index: 9;
    margin: 0 0 0.94rem;
    padding-top: 0.4rem;
    background: #fdfcf7;
  }
  div.site-top { display: contents; }
  div.site-top nav.site-nav { position: sticky; top: 0; z-index: 10; }
  @media (min-width: 48rem) {
    div.site-top {
      display: flow-root;
      position: sticky;
      top: 0;
      z-index: 10;
      background: #fdfcf7;
    }
    div.site-top nav.site-nav { position: static; }
  }
  @media print {
    div.site-top, div.site-top nav.site-nav, p.page-meta.page-meta-sticky, h1.page-title { position: static; }
  }
  p.page-meta {
    font-family: #{FONT_FAMILY};
    font-size: 0.85rem;
    color: #666;
  }
  p.page-meta span.sep { color: #bbb; margin: 0 0.4rem; }
  /* コードブロックのパーリ文は 1 行が長いので, 横にはみ出さず折り返す */
  pre {
    white-space: pre-wrap;
    overflow-wrap: break-word;
    padding: 0.6rem 0.8rem;
    border-radius: 4px;
  }
  /* コードの記法で囲んだパーリ文も等幅にせず本文と同じフォントで描画する */
  pre, code { font-family: #{FONT_FAMILY}; font-size: 0.95em; }
  ol, ul { padding-left: 1.6rem; }
  /* 番号付きリストの番号はリストの左の余白に出る. 1.6rem に収まらない 3 桁
     以上の番号 (対訳の VRI 段落番号 "234. " など) で始まるリストは, 番号の
     桁数に合わせて余白を広げ, 本文の列の左にはみ出さないようにする.
     クラスは wide_list_markers が付ける */
  ol.marker-digits-3 { padding-left: 2.6rem; }
  ol.marker-digits-4 { padding-left: 3.2rem; }
  li { margin: 0.2rem 0; }
  table { border-collapse: collapse; width: 100%; font-size: 0.95rem; }
  th, td { border: 1px solid #ccc; padding: 0.3rem 0.6rem; text-align: left; }
  th {
    font-family: #{FONT_FAMILY};
    background: #f4f1ea;
  }
  ul.page-list { list-style: none; padding-left: 0; }
  /* 表の一覧ページ (write_index が body に wide を付ける) は列が多いので,
     本文の幅 (46rem) より広くする. 番号, 本文 / 註 / 復註のリンク, 文脈,
     日付の列は折り返さない. 画面が表より狭いときは, ページ全体でなく表だけを
     横にスクロールさせる */
  body.wide { max-width: 64rem; }
  body.wide table td:nth-child(-n+5):not(:nth-child(2)) { white-space: nowrap; }
  div.table-scroll { overflow-x: auto; }
  /* セクション一覧の対訳ごとのメタ情報 (モデル, 文脈, 作成日, 更新日). 表の
     セクションでは右の列, リストのセクションではタイトルの後ろに置く.
     文脈と日付は折り返さない. モデル名は長い (複数のモデルをカンマで並べた
     ものもある) ので折り返しに任せる */
  th.index-meta, td.index-meta { font-size: 0.8rem; color: #666; }
  td.index-meta-context { white-space: nowrap; }
  td.index-meta-date { white-space: nowrap; font-variant-numeric: tabular-nums; }
  ul.page-list span.index-meta { font-size: 0.8rem; color: #666; margin-left: 0.4rem; }
  ul.page-list span.index-meta span.sep { color: #bbb; margin: 0 0.3rem; }
  /* 対訳と調査ノートの目次. 狭い画面では H1 の直後に折りたたんで置く */
  nav.toc {
    font-size: 0.9rem;
    background: #f4f1ea;
    padding: 0.5rem 1rem;
    margin: 1rem 0 1.5rem;
    border-radius: 4px;
  }
  nav.toc summary { font-weight: bold; cursor: pointer; }
  nav.toc details[open] summary { margin-bottom: 0.2rem; }
  nav.toc ul { list-style: none; padding-left: 0; margin: 0; }
  nav.toc ul ul { padding-left: 1.2rem; }
  nav.toc li { margin: 0.1rem 0; }
  nav.toc a { text-decoration: none; }
  nav.toc a:hover { text-decoration: underline; }
  /* 対訳の目次. VRI 段落番号を横に並べ, 品や経の名前をその前に置く */
  nav.toc p.toc-group { margin: 0.4rem 0 0.1rem; color: #555; }
  nav.toc ul.toc-paras { display: flex; flex-wrap: wrap; gap: 0 0.8rem; }
  /* 分けた段落の "328 (1)" は番号と連番の間で折り返さない */
  nav.toc ul.toc-paras li { margin: 0; font-variant-numeric: tabular-nums; white-space: nowrap; }
  /* 本文 (46rem) の左に目次を置く余白がある広い画面では, 左に固定して
     スクロールしても出たままにする. 開閉はさせない (TOC_SCRIPT が常に開く).
     float と負の margin で本文の左の余白へ出し, sticky にする. 最初は
     H1 の直後 (タイトルの下) の高さにあり, スクロールすると画面の上に留まる.
     留める位置は, 上に留めたヘッダとナビと対訳のタイトルの H1 (--sticky-top) の
     下端から, H1 の下の余白 (0.94rem) だけ下. ページの先頭での H1 との並びと
     同じにして, H1 が留まったあとに目次だけが動かないようにする */
  @media (min-width: 76rem) {
    nav.toc {
      --toc-width: min(18rem, calc((100vw - 46rem) / 2 - 2.5rem));
      position: sticky;
      top: calc(var(--sticky-top, 0px) + 0.94rem);
      float: left;
      width: var(--toc-width);
      margin: 0 0 0 calc(-1 * (var(--toc-width) + 1.5rem));
      max-height: calc(100vh - var(--sticky-top, 0px) - 1.94rem);
      overflow-y: auto;
      box-sizing: border-box;
      font-size: 0.85rem;
      line-height: 1.5;
    }
    nav.toc summary { list-style: none; pointer-events: none; cursor: default; }
    nav.toc summary::-webkit-details-marker { display: none; }
    nav.toc li { margin: 0.25rem 0; }
  }
  /* 対訳の文と文の間の薄い線. mark_sentences が, 前の文のあとに来るパーリ文の
     <ol> にクラスを付ける. 線は前の文の訳文とこの文のパーリ文の間に入る */
  ol.sentence { border-top: 1px solid #e6e0d2; padding-top: 0.9rem; }
  /* 対訳の語釈行の折りたたみ. fold_gloss が語釈行のリストを details.gloss で包む.
     開いた状態 (既定) では summary を出さず, 包む前と同じ見た目にする.
     たたんだ状態 (html.fold-gloss) では文ごとに小さな「語釈」の印を出し,
     1 文ずつ開けるようにする */
  details.gloss > summary { display: none; font-size: 0.8rem; color: #777; cursor: pointer; }
  html.fold-gloss details.gloss > summary { display: list-item; }
  details.gloss > ul { margin-top: 0.3rem; }
  /* たたんだ状態で開いたページでは, GLOSS_SCRIPT が details を閉じるまでの間も
     語釈行を出さない (一瞬見えたり, アンカーの位置がずれたりするのを防ぐ) */
  html.fold-gloss:not(.gloss-ready) details.gloss > ul { display: none; }
  /* 語釈行をまとめて開閉するボタン. 狭い画面では右下に固定する */
  button.gloss-toggle {
    position: fixed;
    right: 0.8rem;
    bottom: 0.8rem;
    font: inherit;
    font-size: 0.85rem;
    padding: 0.4rem 0.8rem;
    background: #f4f1ea;
    color: #222;
    border: 1px solid #8a7b5c;
    border-radius: 4px;
    cursor: pointer;
  }
  /* ボタンの先頭の三角. 文ごとの「語釈」の印と同じ向きにそろえる (開いている
     ときは下向き, たたんでいるときは右向き). 右向きの三角は絵文字の字形で
     描かれないように, 異体字セレクタ (FE0E) を付ける */
  button.gloss-toggle::before { content: "\\25BC"; font-size: 0.7em; margin-right: 0.45em; }
  html.fold-gloss button.gloss-toggle::before { content: "\\25B6\\FE0E"; }
  /* 広い画面ではボタンを左の目次のすぐ下に置き, 目次と一緒に画面に留める.
     目次の枠 (背景と余白) は nav から details に移し, 目次が長いときは目次の
     中だけをスクロールさせて, ボタンが常に見えるようにする.
     目次のないページでは, ボタンだけを入れた div.gloss-side を同じ位置に置く */
  @media (min-width: 76rem) {
    nav.toc.toc-with-button {
      display: flex;
      flex-direction: column;
      overflow: visible;
      background: none;
      padding: 0;
    }
    nav.toc.toc-with-button details {
      background: #f4f1ea;
      padding: 0.5rem 1rem;
      border-radius: 4px;
      overflow-y: auto;
      min-height: 0;
    }
    div.gloss-side {
      --toc-width: min(18rem, calc((100vw - 46rem) / 2 - 2.5rem));
      position: sticky;
      top: calc(var(--sticky-top, 0px) + 0.94rem);
      float: left;
      width: var(--toc-width);
      margin: 0 0 0 calc(-1 * (var(--toc-width) + 1.5rem));
    }
    button.gloss-toggle { position: static; align-self: flex-start; margin-top: 0.6rem; font-size: 0.8rem; }
    div.gloss-side button.gloss-toggle { margin-top: 0; }
  }
  @media print {
    button.gloss-toggle { display: none; }
  }
  /* 調査ノート一覧の作成日 */
  ul.note-list li { margin: 0.4rem 0; }
  ul.note-list span.note-date { color: #666; font-variant-numeric: tabular-nums; }
  /* 用例集. 1 用例が 1 ブロックで, 出力書式の 1 行の下に折りたたみのメタ情報 */
  div.yorei { margin: 1rem 0; padding-bottom: 0.6rem; border-bottom: 1px solid #e6e0d2; }
  div.yorei p { margin: 0; }
  div.yorei span.yorei-ref { font-weight: bold; }
  div.yorei details { margin-top: 0.3rem; font-size: 0.85rem; color: #555; }
  div.yorei summary { cursor: pointer; color: #777; }
  div.yorei dl { display: grid; grid-template-columns: max-content 1fr; gap: 0.1rem 0.8rem; margin: 0.3rem 0 0 1rem; }
  div.yorei dt { color: #777; }
  div.yorei dd { margin: 0; }
CSS

# meta は先頭の frontmatter の Hash (split_front_matter の戻り値. なければ空).
# abbrev はセクションの略号 (調査ノートにはない)
Page = Struct.new(:dir, :stem, :kind, :number_key, :titles, :md_path, :meta, :abbrev, keyword_init: true) do
  def html_name
    "#{stem}.html"
  end

  # 番号表示用にコーパス接頭辞を除いた部分を返す
  def display_number
    number_key.sub(/\A(#{PREFIX_RE})_/, "")
  end

  # ページの略号. セクションの略号に註は A, 復註は T を付け, 番号を続ける
  # (例 "MN 1", "MNA 1", "MNT 1", "SN 54.1.1", "AN 5.171-180", "DhpA 345-346").
  # 番号はファイル名の数字部分で, 0 埋めを外し, "_" を "." にする. 註釈書の
  # 冒頭部 (序偈など) の 000 はそのまま残す (0 だと段落番号と紛れるため).
  # 略号のないセクション (調査ノート) では nil
  def label
    return nil unless abbrev

    number = display_number.gsub(/\d+/) { |n| n == "000" ? n : n.sub(/\A0+(?=\d)/, "") }.tr("_", ".")
    "#{abbrev}#{KIND_SUFFIXES[kind]} #{number}"
  end
end

# セクションのディレクトリから public/ ルートへの相対パス (例 "../../")
def root_rel(section)
  "../" * (section[:dir].count("/") + 1)
end

# ヘッダで強調する区分. 調査ノートは :notes, それ以外の対訳は :taiyaku
def section_kind(section)
  section[:notes] ? :notes : :taiyaku
end

# ファビコン. 見開きのノートを, サイトの地の色 (#fdfcf7) と見出しの線の茶色
# (#8a7b5c) で描く. 中央の綴じ目は一段濃い茶色にする
FAVICON_SVG = <<~SVG
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">
    <path d="M16 7Q10 4.5 2.5 5.5V26.5Q10 25.5 16 28Z" fill="#fdfcf7" stroke="#8a7b5c" stroke-width="1.8" stroke-linejoin="round"/>
    <path d="M16 7Q22 4.5 29.5 5.5V26.5Q22 25.5 16 28Z" fill="#fdfcf7" stroke="#8a7b5c" stroke-width="1.8" stroke-linejoin="round"/>
    <path d="M16 7V28" stroke="#6b5a3a" stroke-width="2.2"/>
    <path d="M5.5 11.5h7M5.5 16h7M5.5 20.5h7M19.5 11.5h7M19.5 16h7M19.5 20.5h7" stroke="#8a7b5c" stroke-width="1.5" stroke-linecap="round"/>
  </svg>
SVG

# ファイル名から数字部分を数値として比較する自然順ソートキー
def sort_key(stem)
  stem.split(/(\d+)/).map { |part| part.match?(/\A\d+\z/) ? [1, part.to_i] : [0, part] }
end

def collect_pages(section)
  dir_path = File.join(ROOT, section[:dir])
  Dir.glob(File.join(dir_path, "*.md")).filter_map do |path|
    stem = File.basename(path, ".md")
    next unless section[:notes] || stem.match?(TARGET_RE)

    kind =
      case stem
      when ->(_) { section[:notes] } then :main
      when /_attha_/ then :attha
      when /_tika_/ then :tika
      else :main
      end
    Page.new(
      dir: section[:dir],
      stem: stem,
      kind: kind,
      number_key: stem.sub(/_(attha|tika)_/, "_"),
      titles: extract_titles(path),
      md_path: path,
      meta: split_front_matter(File.read(path, encoding: "UTF-8")).first,
      abbrev: section[:abbrev]
    )
  end.sort_by { |page| [sort_key(page.number_key), KIND_LABELS.keys.index(page.kind)] }
end

# H1 見出しをタイトルとして抽出する
# mn では段落番号も H1 のため, 数字だけの見出しは除外する
def extract_titles(path)
  titles = File.readlines(path, encoding: "UTF-8").filter_map do |line|
    text = line[/\A# (.+?)\s*\z/, 1]
    next unless text
    next if text.match?(/\A\d+( \(\d+\))?\z/)
    next if text == META_HEADING

    text
  end
  titles.uniq.join(" / ")
end

# タイトル (見出しの md テキスト) のインライン記法を HTML にする
# Commonmarker の出力から外側の <p> を外して使う. 段落 1 つにならない場合
# (行頭の "1." がリストと解釈されるなど) は記法を解釈せずエスケープだけする
def title_html(md_text)
  # H1 のないページは空文字 (US-ASCII の "" になり Commonmarker が受け付けない)
  return "" if md_text.empty?

  html =Commonmarker.to_html(md_text, options: { render: { hardbreaks: false } }).strip
  html[%r{\A<p>(.*)</p>\z}m, 1] || CGI.escapeHTML(md_text)
end

# <title> 用に, タイトルの記法を外したテキストにする
def title_text(md_text)
  CGI.unescapeHTML(title_html(md_text).gsub(/<[^>]*>/, ""))
end

# 先頭の frontmatter (--- で囲まれた key: value 行) を分離する
# 戻り値: [メタ情報の Hash, frontmatter を除いた本文]
def split_front_matter(md)
  m = md.match(/\A---\n(.*?)\n---\n/m)
  return [{}, md] unless m

  meta = {}
  m[1].each_line do |line|
    key, value = line.chomp.split(/:\s+/, 2)
    meta[key] = value if value && !value.empty?
  end
  [meta, m.post_match]
end

# frontmatter の context (生成時にチャンクへ付けた参照文脈の範囲. taiyaku.sh の
# TAIYAKU_CTX の値を assemble_md.rb が書く) の表示名. 数値は前後に付けた行数で,
# 行は段落一覧の行 (XML の p 要素) を指す. VRI の番号段落の数ではないため
# 「段落」とは表示せず, 単位を付けずに数だけを出す
def context_label(ctx)
  case ctx
  when "none" then "なし"
  when "all" then "全体"
  when /\A\d+\z/ then "前後 #{ctx}"
  else ctx
  end
end

# frontmatter の内容をページ冒頭の一行として表示する.
# sticky が true なら, スクロールしても画面の上に留めるクラスを付ける (対訳だけ)
def front_matter_html(meta, sticky: false)
  parts = []
  if meta["source"]
    href = CGI.escapeHTML(meta["source"])
    name = CGI.escapeHTML(File.basename(meta["source"]))
    # 原文 (VRI の XML) は外部サイトなので, 用例集の原文リンクと同じく新しいタブで開く
    parts << %(原文: <a href="#{href}" target="_blank" rel="noopener">#{name}</a>)
  end
  parts << "作成: #{CGI.escapeHTML(meta['generated'])}" if meta["generated"]
  parts << "更新: #{CGI.escapeHTML(meta['updated'])}" if meta["updated"]
  # 分割生成の途中の対訳 (assemble_md.rb が status: incomplete を書く)
  parts << "未完 (生成途中)" if meta["status"] == "incomplete"
  # 対訳では assemble_md.rb が書く生成モデル, 調査ノートでは作成にかかわったモデル
  parts << "モデル: #{CGI.escapeHTML(meta['models'])}" if meta["models"]
  # 対訳だけが持つ項目
  parts << "文脈: #{CGI.escapeHTML(context_label(meta['context']))}" if meta["context"]
  # 調査ノートだけが持つ項目
  parts << "レビュー: #{CGI.escapeHTML(meta['reviewed'])}" if meta["reviewed"]
  return "" if parts.empty?

  classes = sticky ? "page-meta page-meta-sticky" : "page-meta"
  %(<p class="#{classes}">#{parts.join('<span class="sep">|</span>')}</p>\n)
end

# md テキストの前処理. ソースファイルは変更しない
def preprocess(md)
  lines = md.lines
  result = []
  in_meta = false
  lines.each do |line|
    heading_text = line[/\A#+ (.+?)\s*\z/, 1]
    if heading_text == META_HEADING
      in_meta = true
      next
    end
    if in_meta
      next unless line.start_with?("#")

      in_meta = false
    end
    # 二重番号行の内側番号のピリオドをエスケープする
    result << line.sub(/\A(\d+\. \d+)\./) { "#{$1}\\." }
  end
  result.join
end

# header_ids (Commonmarker 2.x では既定で有効) が見出しの末尾に足す空のリンク.
# GitHub で見出しにマウスを載せるとリンクの印が出る仕組みのためのもので,
# このサイトでは画面に何も出ない. 一方でキーボードの Tab で見えない場所に
# フォーカスが止まり, スクリーンリーダーでは「Link to heading」と読まれるので外す
HEADING_ANCHOR_RE = %r{<a [^>]*class="anchor"></a>}

# Commonmarker は既定で改行を <br> にする (hardbreaks). 対訳はこの挙動に合わせて
# 書かれているが, 調査ノートは 1 段落を 1 行で書く通常の markdown なので false で呼ぶ
# 見出しには既定の header_ids で GitHub と同じ規則の id が付く (目次のリンク先になる).
# id は残し, 末尾の空のリンクだけを外す
def to_html(md, hardbreaks: true)
  html = Commonmarker.to_html(md, options: { extension: { autolink: true }, render: { hardbreaks: hardbreaks } })
  wide_list_markers(html.gsub(HEADING_ANCHOR_RE, ""))
end

# 3 桁以上の番号で始まる番号付きリストに, 番号の桁数のクラスを付ける
# (CSS の ol.marker-digits-3 などが余白を広げる). 4 桁を超える番号は 4 桁と同じ扱い.
# 文番号など 1〜2 桁の番号のリストは変えない. 2 桁でも "99. " のように幅の広い
# 数字では 2px ほど出るが, 文番号の 9 と 10 の前後で本文の左端がずれるほうを避ける
def wide_list_markers(html)
  html.gsub(/<ol start="(\d{3,})">/) do
    %(<ol start="#{$1}" class="marker-digits-#{[$1.size, 4].min}">)
  end
end

# 対訳の文と文の間に薄い線を引くための印を付ける. 対訳では文が「パーリ文の <ol>,
# 語釈行の <ul>, 訳文 (→ で始まる <p>)」の順に並ぶので, 前の文の語釈行か訳文の
# あとに来るパーリ文の <ol> にクラス sentence を付ける (線は CSS の ol.sentence).
# 見出しのあとの最初の文には付けない. 段落の原文 (見出しの直後の <ol> と, それに
# 続く <p>) には語釈行も訳文もないので, 原文の途中に線は入らない.
# fold_gloss より前に, 語釈行がまだ素の <ul> のうちに呼ぶ
def mark_sentences(html)
  depth = 0
  seen = false
  out = +""
  html.each_line do |line|
    case line
    when /\A<h[1-6]\b/
      seen = false if depth.zero?
    when /\A<(ul|ol|blockquote)\b[^>]*>\n\z/
      if depth.zero?
        if $1 == "ol" && seen
          line = line.include?('class="') ? line.sub('class="', 'class="sentence ') : line.sub("<ol", '<ol class="sentence"')
        end
        seen = true if $1 == "ul"
      end
      depth += 1
    when %r{\A</(ul|ol|blockquote)>\n\z}
      depth -= 1
    else
      seen = true if depth.zero? && line.start_with?("<p>→")
    end
    out << line
  end
  out
end

# 語釈行を包む details の開始タグ. 既定で開いておき, JavaScript が無効でも
# 包む前と同じように読めるようにする
GLOSS_OPEN = %(<details class="gloss" open>\n<summary>語釈</summary>\n)

# 見出しにこの語がある節の箇条書きは語釈行ではない (意訳の中の箇条書き,
# 出典や凡例の一覧) ので包まない
NON_GLOSS_HEADING_RE = /意訳|出典|凡例|文献/

# 対訳の語釈行 (`*` で始まる行のリスト) を, 文ごとに折りたためるように details で包む.
# 対訳では文が「パーリ文の <ol>, 語釈行の <ul>, 訳文の <p>」の順に並ぶので,
# ほかのリストや引用の中にない <ul> を語釈行とみなす. 語の分解を書いた入れ子の
# <ul> は, 外側の <ul> と一緒に包まれる. 古い形式の対訳にある, パーリ文を見出しに
# した直後の <ul> も同じ扱いになる.
# Commonmarker はリストと引用の開始タグと終了タグを単独の行に出すので,
# 行ごとに深さを数える
def fold_gloss(html)
  depth = 0
  skip = false
  wrapping = false
  out = +""
  html.each_line do |line|
    case line
    when /\A<h[1-6]\b/
      skip = line.match?(NON_GLOSS_HEADING_RE) if depth.zero?
      out << line
    when /\A<(ul|ol|blockquote)\b[^>]*>\n\z/
      if depth.zero? && $1 == "ul" && !skip
        out << GLOSS_OPEN
        wrapping = true
      end
      depth += 1
      out << line
    when %r{\A</(ul|ol|blockquote)>\n\z}
      depth -= 1
      out << line
      if depth.zero? && wrapping
        out << "</details>\n"
        wrapping = false
      end
    else
      out << line
    end
  end
  out
end

# 語釈行の開閉の状態を保存する localStorage のキー. 公開先のオリジンはほかの
# サイトと共有するので, サイト名を前に付ける
GLOSS_STORAGE_KEY = "pali-ai-notes.gloss"

# 語釈行をまとめて開閉するボタン. JavaScript が無効なら出さない
# (GLOSS_SCRIPT が hidden を外す). ラベルも GLOSS_SCRIPT が状態に合わせて入れる
GLOSS_BUTTON = %(<button type="button" class="gloss-toggle" hidden></button>)

# <head> に置く. 保存した状態が「たたむ」なら, 本文を描く前に html に
# fold-gloss を付ける. localStorage が使えない環境では既定 (開いた状態) のままにする
GLOSS_HEAD_SCRIPT = <<~HTML.chomp
  <script>
    try { if (localStorage.getItem("#{GLOSS_STORAGE_KEY}") === "fold") document.documentElement.classList.add("fold-gloss"); } catch (e) {}
  </script>
HTML

# 本文の末尾に置く. html の fold-gloss に合わせて全部の語釈行を開閉し,
# ボタンで切り替えた状態を保存する
GLOSS_SCRIPT = <<~HTML.chomp
  <script>
    (function () {
      var root = document.documentElement;
      var list = document.querySelectorAll("details.gloss");
      var button = document.querySelector("button.gloss-toggle");
      function apply() {
        var fold = root.classList.contains("fold-gloss");
        for (var i = 0; i < list.length; i++) list[i].open = !fold;
        button.textContent = fold ? "語釈をひらく" : "語釈をたたむ";
      }
      // 画面の上端 (上端に留めたヘッダやナビがあればその下端) にかかっている
      // 見出しかパーリ文か訳文を目印にして, 切り替えの前後で読んでいる位置を保つ
      function anchor() {
        var edge = parseFloat(getComputedStyle(root).getPropertyValue("--sticky-top")) || 0;
        var els = document.querySelectorAll("main > h1, main > h2, main > h3, main > h4, main > ol, main > p");
        for (var i = 0; i < els.length; i++) {
          if (els[i].getBoundingClientRect().bottom > edge) return els[i];
        }
        return null;
      }
      apply();
      root.classList.add("gloss-ready");
      button.hidden = false;
      button.addEventListener("click", function () {
        var el = anchor();
        var before = el ? el.getBoundingClientRect().top : 0;
        var fold = root.classList.toggle("fold-gloss");
        try { localStorage.setItem("#{GLOSS_STORAGE_KEY}", fold ? "fold" : "open"); } catch (e) {}
        apply();
        if (el) window.scrollBy(0, el.getBoundingClientRect().top - before);
      });
    })();
  </script>
HTML

# id 付きで出力した調査ノートの H2 / H3
TOC_HEADING_RE = %r{<h([23]) id="([^"]+)">(.*?)</h\1>}m

# 広い画面 (CSS の @media と同じ幅) では目次の details を開いたままにする
TOC_SCRIPT = <<~HTML.chomp
  <script>
    (function () {
      var details = document.querySelector("nav.toc details");
      var wide = window.matchMedia("(min-width: 76rem)");
      function sync() { if (wide.matches) details.open = true; }
      sync();
      wide.addEventListener("change", sync);
    })();
  </script>
HTML

# 調査ノートの目次の中身. H2 とその下の H3 を入れ子にする
# H2 が 1 つ以下のノートには付けない (nil を返す)
def notes_toc_list(html)
  headings = html.scan(TOC_HEADING_RE)
  return nil if headings.count { |level, _id, _inner| level == "2" } < 2

  entries = []
  headings.each do |level, id, inner|
    # 見出しの中のリンクは目次のリンクと入れ子になるので外す
    link = %(<a href="##{id}">#{inner.strip.gsub(%r{</?a\b[^>]*>}, "")}</a>)
    if level == "2" || entries.empty?
      entries << [link, []]
    else
      entries.last[1] << link
    end
  end
  items = entries.map do |link, children|
    sub = children.empty? ? "" : "<ul>#{children.map { |c| "<li>#{c}</li>" }.join}</ul>"
    "<li>#{link}#{sub}</li>"
  end
  "<ul>\n#{items.join("\n")}\n</ul>"
end

# id 付きで出力した対訳の H1 / H2
TAIYAKU_TOC_HEADING_RE = %r{<h([12]) id="([^"]+)">(.*?)</h\1>}m

# VRI 段落番号の見出し. 長い段落を分けた "234 (1)" "234 (2)" は, 段落番号と分割の
# 連番に分けて取り出す (段落の数は番号で数えるので, 同じ 1 つの段落になる).
# 偈文の註釈書 (Dhp-a, Thag-a など) で複数の偈の範囲をラベルにした "769-793 (1)" も
# 1 つの段落として扱う. 段落番号は H2 のファイルが多いが, 古い形式 (mn_061 など)
# では H1 にある
PARAGRAPH_HEADING_RE = /\A(\d+(?:-\d+)?)(?: \((\d+)\))?\z/

# 対訳の目次の中身. VRI 段落番号を横に並べ, 段落番号でない H1 (品, 経, 論の
# 章などの名前) があればその前に見出しとして置く. 長い段落を分けた "328 (1)"
# "328 (2)" は, 分割の部分を 1 つずつ見出しのとおりに載せ, どの部分にも直接
# 飛べるようにする. 先頭の H1 はページのタイトルなので載せない.
# ### 対訳 などの段落の中の見出しは載せない.
# 段落が 1 つだけのページは, 段落を分けてあれば分割の部分の目次
# (single_paragraph_toc_list) にし, 分けていなければ付けない (nil を返す)
def taiyaku_toc_list(html)
  groups = []
  seen = {}
  parts = []
  first_h1 = true
  html.scan(TAIYAKU_TOC_HEADING_RE).each do |level, id, inner|
    text = CGI.unescapeHTML(inner.gsub(/<[^>]*>/, "")).strip
    if (m = text.match(PARAGRAPH_HEADING_RE))
      groups << [nil, []] if groups.empty?
      parts << [m[1], m[2], id]
      seen[m[1]] = true
      label = m[2] ? "#{m[1]} (#{m[2]})" : m[1]
      groups.last[1] << %(<li><a href="##{id}">#{label}</a></li>)
    elsif level == "1"
      groups << [first_h1 ? nil : inner.strip.gsub(%r{</?a\b[^>]*>}, ""), []]
      first_h1 = false
    end
  end
  return single_paragraph_toc_list(parts) if seen.size < 2

  groups.filter_map do |label, items|
    next if label.nil? && items.empty?

    parts = []
    parts << %(<p class="toc-group">#{label}</p>) if label
    parts << %(<ul class="toc-paras">#{items.join}</ul>) unless items.empty?
    parts.join("\n")
  end.join("\n")
end

# 段落 (VRI 段落番号か偈の範囲) が 1 つだけのページの目次の中身. parts は
# 段落見出しごとの [番号, 分割の連番, id]. 長い段落を "769-793 (1)" "769-793 (2)" と
# 分けてあれば, 番号を見出しにして分割の連番 "(1)" "(2)" を並べる (番号は全部同じ
# なので繰り返さない). 分けていない (段落見出しが 1 つ以下) なら付けない (nil を返す)
def single_paragraph_toc_list(parts)
  return nil if parts.size < 2

  items = parts.map { |_number, part, id| %(<li><a href="##{id}">(#{part})</a></li>) }
  %(<p class="toc-group">#{parts.first[0]}</p>\n<ul class="toc-paras">#{items.join}</ul>)
end

# H1 の直後に目次を差し込む. list は目次の中身で, nil なら何もしない
# 狭い画面では折りたたんでおき, 冒頭 (ノートの答え, 対訳の最初の段落) を
# 押し下げないようにする. 広い画面では CSS で本文の左に固定する.
# button は語釈行を開閉するボタン (対訳だけ. なければ nil) で, 目次の nav の中の
# 末尾に入れる. 目次のないページでは, ボタンだけを入れた div を同じ場所に置く.
# 画面のどこに出すかは CSS が決める (広い画面では目次のすぐ下, 狭い画面では右下)
def insert_toc(html, list, button: nil)
  return html unless list || button

  toc =
    if list && button
      %(<nav class="toc toc-with-button">\n<details>\n<summary>目次</summary>\n#{list}\n</details>\n#{button}\n</nav>\n#{TOC_SCRIPT}\n)
    elsif list
      %(<nav class="toc">\n<details>\n<summary>目次</summary>\n#{list}\n</details>\n</nav>\n#{TOC_SCRIPT}\n)
    else
      %(<div class="gloss-side">\n#{button}\n</div>\n)
    end
  # H1 のないページは本文の先頭に置く
  return toc + html unless html.include?("</h1>")

  html.sub("</h1>\n", "</h1>\n#{toc}")
end

# 同じディレクトリ内の相対 .md リンク (例 "](foo.md)" "](foo.md#sec)") を .html に張り替える
# URL スキームやパス区切りを含むリンクは対象外
def rewrite_md_links(md)
  md.gsub(/\]\(([\w.-]+)\.md(#[^)]*)?\)/) { "](#{$1}.html#{$2})" }
end

# Google タグ (Google Tag Manager コンテナ GTM-W32FX5TH)
# Google の指示に従い, 全ページの <head> の直後に 1 つだけ置く
GOOGLE_TAG = <<~HTML.chomp
  <script async src="https://www.googletagmanager.com/gtm.js?id=GTM-W32FX5TH"></script>
  <script>
    window.dataLayer = window.dataLayer || [];
    function gtag(){dataLayer.push(arguments);}
    gtag('js', new Date());
  </script>
HTML

# 全ページ共通のヘッダ. root はページから public/ ルートへの相対パス (ルートでは "")
# current は今いる区分 (:taiyaku / :notes / :yorei) で, そのリンクを強調する
def site_header_html(root, current)
  links = [
    [:taiyaku, "対訳", TAIYAKU_INDEX],
    [:notes, "調査ノート", "notes/index.html"],
    [:yorei, "用例集", YOREI_INDEX],
  ].map do |key, label, href|
    attr = key == current ? ' class="current"' : ""
    %(<a href="#{root}#{href}"#{attr}>#{label}</a>)
  end
  <<~HTML.chomp
    <header class="site-header">
    <a class="site-title" href="#{root}index.html">#{CGI.escapeHTML(SITE_TITLE)}</a>
    <nav class="global-nav">#{links.join}</nav>
    </header>
  HTML
end

# ページ先頭の共通ヘッダとナビ (div.site-top) の直後に置く. 画面の上端に留めた
# 部分の高さを測り, ヘッダとナビの分を --site-top に, 対訳のメタ情報の行まで
# 含めた分を --title-top に, 対訳のタイトルの H1 まで含めた分を --sticky-top に
# 入れる. 留める部分は画面の幅で変わる
# (広い画面では div.site-top 全体, 狭い画面ではナビの行だけ) ので, CSS が
# sticky にしているほうを測る. ナビの行はリンクの数と画面の幅で行数が変わるため,
# 高さは CSS に固定値で書けない. 本文より前で実行し, アンカー付きの URL で
# 開いたときの位置にも効くようにする
SITE_TOP_SCRIPT = <<~HTML.chomp
  <script>
    (function () {
      var top = document.querySelector("div.site-top");
      var nav = top.querySelector("nav.site-nav");
      function sync() {
        var el = getComputedStyle(top).position === "sticky" ? top : nav;
        var site = el ? Math.round(el.getBoundingClientRect().height) : 0;
        var meta = document.querySelector("p.page-meta-sticky");
        var title = document.querySelector("h1.page-title");
        var titleTop = site + (meta ? Math.round(meta.getBoundingClientRect().height) : 0);
        var height = titleTop + (title ? Math.round(title.getBoundingClientRect().height) : 0);
        document.documentElement.style.setProperty("--site-top", site + "px");
        document.documentElement.style.setProperty("--title-top", titleTop + "px");
        document.documentElement.style.setProperty("--sticky-top", height + "px");
      }
      sync();
      window.syncStickyTop = sync;
      window.addEventListener("resize", sync);
    })();
  </script>
HTML

# 対訳のタイトルの H1 (h1.page-title) の直後に置く. SITE_TOP_SCRIPT はメタ情報の
# 行と H1 より前で実行されるので, H1 が読み込まれたところで高さを測り直す
PAGE_TITLE_SCRIPT = "<script>syncStickyTop();</script>"

# body_class は <body> に付けるクラス (表の一覧ページを広くするのに使う)
# head は <head> の末尾に足す HTML (語釈行の開閉の状態を先に反映するスクリプト)
def render_layout(title:, root:, nav:, body:, current: nil, body_class: nil, head: nil)
  <<~HTML
    <!DOCTYPE html>
    <html lang="ja">
    <head>
    #{GOOGLE_TAG}
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>#{CGI.escapeHTML(title)}</title>
    <link rel="stylesheet" href="#{root}style.css">
    <link rel="icon" href="#{root}favicon.svg" type="image/svg+xml">#{head ? "\n#{head}" : ''}
    </head>
    <body#{body_class ? %( class="#{body_class}") : ''}>
    <div class="site-top">
    #{site_header_html(root, current)}
    #{nav}
    </div>
    #{SITE_TOP_SCRIPT}
    <main>
    #{body}
    </main>
    #{nav}
    </body>
    </html>
  HTML
end

# パンくずの先頭. 対訳のセクションは「対訳」から始める.
# 調査ノートはヘッダの「調査ノート」が一覧そのものなので何も置かない
def parent_crumbs(section)
  section[:notes] ? [] : [["対訳", "#{root_rel(section)}#{TAIYAKU_INDEX}"]]
end

# リンクが 1 つもない (今いるページの名前だけの) ナビは見出しと重なるので出さない
def nav_html(items)
  return "" if items.none? { |_label, href| href }

  links = items.map do |label, href|
    if href
      %(<a href="#{href}">#{CGI.escapeHTML(label)}</a>)
    else
      CGI.escapeHTML(label)
    end
  end
  %(<nav class="site-nav">#{links.join('<span class="sep">|</span>')}</nav>)
end

# 対訳は改行を <br> にする. 調査ノートは通常の markdown として変換する
# どちらも見出しに id を付けて目次を付ける.
# 対訳は語釈行を折りたためるようにし, 語釈行のあるページには開閉のボタンと
# スクリプトを付ける
def body_html(md, notes:)
  if notes
    html = to_html(md, hardbreaks: false)
    insert_toc(html, notes_toc_list(html))
  else
    html = fold_gloss(mark_sentences(to_html(md)))
    return insert_toc(html, taiyaku_toc_list(html)) unless html.include?(GLOSS_OPEN)

    "#{insert_toc(html, taiyaku_toc_list(html), button: GLOSS_BUTTON)}#{GLOSS_SCRIPT}\n"
  end
end

# 対訳の略号 (Page#label) を "[MN 1] " の形で最初の H1 の先頭に置く. H1 がなければ
# 略号だけの H1 を先頭に足す (目次は insert_toc がすでに先頭に置いているので,
# その前に入る). 経名と同じ大きさで, 括弧で区切る.
# この H1 がページのタイトルで, スクロールしても画面の上に留める (CSS の
# h1.page-title). クラスを付け, 直後に高さを測り直すスクリプトを置く
def insert_label(html, label)
  bracketed = CGI.escapeHTML(bracket_label(label))
  unless html.include?("</h1>")
    return %(<h1 class="page-title">#{bracketed}</h1>\n#{PAGE_TITLE_SCRIPT}\n) + html
  end

  html.sub(%r{<h1\b([^>]*)>(.*?)</h1>\n}m) do
    %(<h1 class="page-title"#{$1}>#{bracketed} #{$2}</h1>\n#{PAGE_TITLE_SCRIPT}\n)
  end
end

# 略号を H1 やタブのタイトルに出すときの形
def bracket_label(label)
  "[#{label}]"
end

def write_page(page, section, pages)
  # 前後は同じ種別の中で番号順に張る
  same_kind = pages.select { |p| p.kind == page.kind }
  index = same_kind.index(page)
  prev_page = index > 0 ? same_kind[index - 1] : nil
  next_page = same_kind[index + 1]

  items = parent_crumbs(section)
  items << ["#{section[:name]} 一覧", "index.html"]
  # 調査ノートは番号順の並びに意味がないので前後リンクを張らない
  unless section[:notes]
    items << ["← #{prev_page.label}", prev_page.html_name] if prev_page
    items << ["#{next_page.label} →", next_page.html_name] if next_page
  end
  # 同じ番号の本文 / 註 / 復註への相互リンク
  pages.each do |other|
    next if other == page || other.number_key != page.number_key

    items << [KIND_LABELS[other.kind], other.html_name]
  end

  meta, body_md = split_front_matter(File.read(page.md_path, encoding: "UTF-8"))
  md = preprocess(body_md)
  md = rewrite_md_links(md) if section[:notes]
  body = body_html(md, notes: section[:notes])
  # 対訳は略号 (MN 1 など) をタブのタイトルと H1 の先頭に付ける. H1 のない
  # ページ (偈だけのダンマパダなど) では略号だけの H1 を置く
  if page.label
    title = page.titles.empty? ? bracket_label(page.label) : "#{bracket_label(page.label)} #{title_text(page.titles)}"
    body = insert_label(body, page.label)
  else
    title = page.titles.empty? ? page.stem : title_text(page.titles)
  end
  html = render_layout(
    title: "#{title} - #{section[:name]}",
    root: root_rel(section),
    current: section_kind(section),
    nav: nav_html(items),
    body: front_matter_html(meta, sticky: !page.label.nil?) + body,
    head: body.include?(GLOSS_BUTTON) ? GLOSS_HEAD_SCRIPT : nil
  )
  File.write(File.join(OUT_DIR, page.dir, page.html_name), html)
end

# セクション一覧に出す frontmatter の項目. [キー, 列の見出し, 日付かどうか]
INDEX_META_COLUMNS = [
  ["models", "モデル", false],
  ["context", "文脈", false],
  ["generated", "作成", true],
  ["updated", "更新", true]
].freeze

# 一覧の 1 ページ分の frontmatter の項目の表示 (HTML エスケープ済み). なければ nil
def index_meta_value(page, key)
  value = page.meta[key]
  return nil unless value

  CGI.escapeHTML(key == "context" ? context_label(value) : value)
end

# 表の一覧の 1 行 (同じ番号の本文, 註, 復註) のメタ情報の列の中身. 行の全ページで
# 値が同じならそのまま 1 つ出し, 違えば "本文: ..." のように区分を付けて
# 1 行ずつ出す. 値のないページは出さない
def index_meta_cell(group, key)
  values = group.filter_map do |page|
    value = index_meta_value(page, key)
    [KIND_LABELS[page.kind], value] if value
  end
  return "" if values.empty?
  return values.first[1] if values.map(&:last).uniq.size == 1

  values.map { |label, value| "#{label}: #{value}" }.join("<br>")
end

# リストの一覧の 1 ページ分のメタ情報. 値のある項目を | で区切って並べる.
# 表と違って列の見出しがないので, モデル以外には項目名を付ける (モデル名は
# それと分かるので付けない). 1 つもなければ空文字列
def index_meta_span(page)
  parts = INDEX_META_COLUMNS.filter_map do |key, label, _date|
    value = index_meta_value(page, key)
    next unless value

    key == "models" ? value : "#{label}: #{value}"
  end
  return "" if parts.empty?

  %( <span class="index-meta">#{parts.join('<span class="sep">|</span>')}</span>)
end

def index_body(section, pages)
  grouped = pages.group_by(&:number_key)
  # 調査ノートはタイトルのリスト, 註や復註を持つセクションは表,
  # 本文だけのセクションは番号付きの単純なリスト
  if section[:notes]
    # 作成日 (frontmatter の generated) の新しい順. 同じ日付どうしはファイル名順
    # generated のないノートは末尾に置く
    notes = pages.map do |page|
      meta, = split_front_matter(File.read(page.md_path, encoding: "UTF-8"))
      [page, meta]
    end
    notes.sort! do |(a, a_meta), (b, b_meta)|
      [b_meta["generated"].to_s, sort_key(a.stem)] <=> [a_meta["generated"].to_s, sort_key(b.stem)]
    end
    items = notes.map do |page, meta|
      title = page.titles.empty? ? CGI.escapeHTML(page.stem) : title_html(page.titles)
      date = meta["generated"] ? %(<span class="note-date">#{CGI.escapeHTML(meta['generated'])}</span> ) : ""
      # reviewed が none のノートだけをレビュー待ちとする. reviewed の行がない
      # ノートはレビューの有無の記録がない (未レビューとは限らない) ので何も付けない
      pending = meta["reviewed"] == "none" ? " (レビュー待ち)" : ""
      %(<li>#{date}<a href="#{page.html_name}">#{title}</a>#{pending}</li>)
    end
    <<~HTML
      <h1>#{CGI.escapeHTML(section[:name])}</h1>
      <ul class="page-list note-list">
      #{items.join("\n")}
      </ul>
    HTML
  elsif pages.any? { |p| p.kind != :main }
    rows = grouped.map do |_key, group|
      title_page = group.min_by { |p| KIND_LABELS.keys.index(p.kind) }
      links = KIND_LABELS.keys.map do |kind|
        page = group.find { |p| p.kind == kind }
        page ? %(<a href="#{page.html_name}">#{KIND_LABELS[kind]}</a>) : ""
      end
      meta_cells = INDEX_META_COLUMNS.map do |key, _label, date|
        classes = ["index-meta", ("index-meta-date" if date), ("index-meta-context" if key == "context")].compact.join(" ")
        %(<td class="#{classes}">#{index_meta_cell(group, key)}</td>)
      end
      <<~ROW
        <tr>
        <td>#{CGI.escapeHTML(title_page.display_number)}</td>
        <td>#{title_html(title_page.titles)}</td>
        <td>#{links[0]}</td><td>#{links[1]}</td><td>#{links[2]}</td>
        #{meta_cells.join}
        </tr>
      ROW
    end
    meta_heads = INDEX_META_COLUMNS.map { |_key, label, _date| %(<th class="index-meta">#{label}</th>) }
    <<~HTML
      <h1>#{CGI.escapeHTML(section[:name])}</h1>
      <div class="table-scroll">
      <table>
      <tr><th>番号</th><th>タイトル</th><th>本文</th><th>註</th><th>復註</th>#{meta_heads.join}</tr>
      #{rows.join}
      </table>
      </div>
    HTML
  else
    items = pages.map do |page|
      %(<li><a href="#{page.html_name}">#{CGI.escapeHTML(page.display_number)}</a> #{title_html(page.titles)}#{index_meta_span(page)}</li>)
    end
    <<~HTML
      <h1>#{CGI.escapeHTML(section[:name])}</h1>
      <ul class="page-list">
      #{items.join("\n")}
      </ul>
    HTML
  end
end

def write_index(section, pages)
  items = parent_crumbs(section) + [["#{section[:name]} 一覧", nil]]
  # 表の一覧 (註や復註を持つセクション) は列が多いので本文より広くする
  table = !section[:notes] && pages.any? { |p| p.kind != :main }
  html = render_layout(
    title: "#{section[:name]} 一覧",
    root: root_rel(section),
    current: section_kind(section),
    nav: nav_html(items),
    body: index_body(section, pages),
    body_class: table ? "wide" : nil
  )
  File.write(File.join(OUT_DIR, section[:dir], "index.html"), html)
end

# 外部リンクを新しいタブで開くようにする. サイト自身 (SITE_URL) を指すリンクは除く
# md には target を書けない (GitHub も取り除く) ため, ビルド時に HTML へ足す
def open_external_links_in_new_tab(html)
  html.gsub(%r{<a href="(https?://[^"]*)"}) do
    href = Regexp.last_match(1)
    href.start_with?(SITE_URL) ? $& : %(<a href="#{href}" target="_blank" rel="noopener")
  end
end

# セクション一覧のリスト (各セクションの一覧ページへのリンクと件数)
# トップページと対訳一覧ページで共用する. どちらも public/ ルート直下に置く
def section_list_html(section_pages)
  items = section_pages.map do |section, pages|
    %(<li><a href="#{section[:dir]}/index.html">#{CGI.escapeHTML(section[:name])}</a> (#{pages.size} 件)</li>)
  end
  <<~HTML
    <ul class="page-list">
    #{items.join("\n")}
    </ul>
  HTML
end

def write_top(section_pages, yorei_count)
  readme_html = to_html(File.read(File.join(ROOT, "README.md"), encoding: "UTF-8"))
  readme_html = open_external_links_in_new_tab(readme_html)
  # README 冒頭の H1 はサイト名でヘッダと重なるので, トップページでは外す
  readme_html = readme_html.sub(%r{\A\s*<h1[ >].*?</h1>\n?}m, "")
  # 「システムプロンプト」「ディレクトリ構成」の節はリポジトリ内のファイルの説明で
  # サイトの読者には関係ないので, トップページでは次の H2 (なければ末尾) まで外す
  %w[システムプロンプト ディレクトリ構成].each do |heading|
    readme_html = readme_html.sub(%r{<h2[ >][^\n]*?#{heading}.*?(?=<h2[ >]|\z)}m, "")
  end
  corpus, notes = section_pages.partition { |section, _pages| !section[:notes] }
  lists_html = <<~HTML
    <h2>対訳</h2>
    <p>パーリ原文を文ごとに区切り, 語ごとの意味と文法の説明, 訳文を並べたものです.
    経や論によっては註釈書 (註) や復註の対訳もあります.</p>
    #{section_list_html(corpus)}
    <h2>調査ノート</h2>
    <p>パーリ文を読んでいて出てきた疑問 (語義, 文法, 文献など) を調べてまとめたものです.</p>
    #{section_list_html(notes)}
    <h2>用例集</h2>
    <p>#{YOREI_DESCRIPTION}</p>
    <ul class="page-list">
    <li><a href="#{YOREI_INDEX}">用例集</a> (#{yorei_count} 件)</li>
    </ul>
  HTML
  # 一覧は README の「データソース」見出しの直前に差し込む. 見出しがなければ末尾に置く
  insert_at = readme_html.index(/<h2[^>]*>データソース/) || readme_html.size
  body = readme_html.dup.insert(insert_at, lists_html)
  # トップページはヘッダのサイト名が自身を指すので, パンくずのナビは置かない
  html = render_layout(
    title: SITE_TITLE,
    root: "",
    nav: "",
    body: body
  )
  File.write(File.join(OUT_DIR, "index.html"), html)
end

# 対訳のセクション一覧のページ. 内容はトップページの「対訳」と同じ
def write_taiyaku_index(section_pages)
  corpus = section_pages.reject { |section, _pages| section[:notes] }
  html = render_layout(
    title: "対訳 - #{SITE_TITLE}",
    root: "",
    current: :taiyaku,
    nav: "",
    body: "<h1>対訳</h1>\n#{section_list_html(corpus)}"
  )
  File.write(File.join(OUT_DIR, TAIYAKU_INDEX), html)
end

# 用例集の説明. トップページと用例集のページで使う
YOREI_DESCRIPTION = "パーリ語句の用例を, 辞書の用例欄のように出典・原文・訳の形で集めたものです."

# 用例集のメタ情報の表示名. 用例の出力書式 (出典, 原文, 訳) にない項目で,
# ページでは折りたたみの中に置く. ここにない項目も項目名のまま表示する
YOREI_META_LABELS = {
  "words" => "見出し語",
  "note" => "補足",
  "pts" => "PTS",
  "file" => "ファイル",
  "para" => "段落",
  "added" => "作成日",
  "model" => "モデル",
}.freeze
YOREI_LINE_FIELDS = %w[ref text ja].freeze

# 用例集を読む. scripts/yorei.py の load_store と同じく, 1 行が
# "- key: 値" (項目の先頭) か "  key: 値" で, 値は JSON の形とみなす
def load_yorei(path)
  return [] unless File.exist?(path)

  records = []
  File.foreach(path, encoding: "UTF-8").with_index(1) do |line, i|
    line = line.chomp
    next if line.strip.empty? || line.lstrip.start_with?("#")

    m = line.match(/\A(- |  )([a-z_]+): (.*)\z/)
    raise "#{path}:#{i}: 解釈できない行: #{line}" if !m || (m[1] == "  " && records.empty?)

    records << {} if m[1] == "- "
    records.last[m[2]] = JSON.parse(m[3])
  end
  records
end

# 用例のメタ情報 1 項目の値を HTML にする
def yorei_meta_value(key, value)
  case key
  when "words" then Array(value).map { |w| CGI.escapeHTML(w.to_s) }.join(", ")
  when "file" then %(<a href="#{VRI_XML_BASE}#{CGI.escapeHTML(value.to_s)}.xml" target="_blank" rel="noopener">#{CGI.escapeHTML(value.to_s)}</a>)
  when "para" then "VRI §#{CGI.escapeHTML(value.to_s)}"
  else CGI.escapeHTML(value.to_s)
  end
end

# 用例 1 件. 出典・原文・訳は用例の出力書式 (yorei コマンドの回答と同じ 1 行) で
# 見せ, それ以外の項目は折りたたみの中に並べる
def yorei_html(rec)
  line = %(<span class="yorei-ref">#{CGI.escapeHTML(rec["ref"].to_s)}</span> ) +
         %((<span lang="pi">#{CGI.escapeHTML(rec["text"].to_s)}</span>) ) +
         %(「#{CGI.escapeHTML(rec["ja"].to_s)}」)
  keys = YOREI_META_LABELS.keys.select { |k| rec.key?(k) }
  keys += rec.keys - YOREI_META_LABELS.keys - YOREI_LINE_FIELDS
  meta = keys.map do |k|
    %(<dt>#{CGI.escapeHTML(YOREI_META_LABELS.fetch(k, k))}</dt><dd>#{yorei_meta_value(k, rec[k])}</dd>)
  end
  details = meta.empty? ? "" : %(\n<details><summary>詳細</summary><dl>#{meta.join}</dl></details>)
  %(<div class="yorei">\n<p>#{line}</p>#{details}\n</div>)
end

# 用例集を 1 ページにする. 並びは用例集の順 (scripts/yorei.py が経蔵, 律蔵,
# 論蔵, 註, 復註, Vism の順に整えている)
def write_yorei(records)
  html = render_layout(
    title: "用例集 - #{SITE_TITLE}",
    root: "",
    current: :yorei,
    nav: "",
    body: <<~HTML
      <h1>用例集</h1>
      <p>#{YOREI_DESCRIPTION} (#{records.size} 件)</p>
      #{records.map { |rec| yorei_html(rec) }.join("\n")}
    HTML
  )
  File.write(File.join(OUT_DIR, YOREI_INDEX), html)
end

# public/ 配下を全消し再生成する. Dir.glob は既定でドットファイルを含まないため
# .gitkeep は残る
FileUtils.rm_rf(Dir.glob(File.join(OUT_DIR, "*")))
FileUtils.mkdir_p(OUT_DIR)

total_md = 0
total_html = 0
section_pages = SECTIONS.map do |section|
  pages = collect_pages(section)
  FileUtils.mkdir_p(File.join(OUT_DIR, section[:dir]))
  pages.each { |page| write_page(page, section, pages) }
  write_index(section, pages)
  generated = Dir.glob(File.join(OUT_DIR, section[:dir], "*.html")).size - 1
  puts "#{section[:dir]}: #{pages.size} md -> #{generated} html"
  total_md += pages.size
  total_html += generated
  [section, pages]
end

yorei_records = load_yorei(YOREI_STORE)
write_top(section_pages, yorei_records.size)
write_taiyaku_index(section_pages)
write_yorei(yorei_records)
File.write(File.join(OUT_DIR, "style.css"), CSS)
File.write(File.join(OUT_DIR, "favicon.svg"), FAVICON_SVG)

raise "md と html の件数が一致しません (md=#{total_md} html=#{total_html})" if total_md != total_html

puts "計 #{total_md} ページ + 一覧 #{SECTIONS.size} + 対訳一覧 1 + 用例集 1 (#{yorei_records.size} 件) + トップ 1"
