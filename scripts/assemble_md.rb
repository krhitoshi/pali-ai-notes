# チャンクと生成結果から対訳 md を組み立てるスクリプト
#
# 使い方:
#   ruby scripts/assemble_md.rb <workdir> <out_md> <date> <model_label> [headings] \
#     [--source <url>] [--struct <file>] [--context <none|all|N>] [--excerpt]
#
# 例:
#   ruby scripts/assemble_md.rb work sn/sn_54_1_10_fable5.md 2026/07/12 "Claude Fable 5 High"
#   ruby scripts/assemble_md.rb work dhammapada/dhp_attha_345-346.md 2026/07/26 \
#     "Claude Fable 5 High" "1:345-346,4:345-346,5:345-346"
#
# - <workdir> には extract_chunks.rb の chunk_NN.txt と生成結果 out_NN.md を置く
# - 原文ブロックは chunk_NN.txt から byte-exact でコピーする (LLM 出力を使わない)
# - out_NN.md はコードブロックのフェンスを外して「### 対訳」以下を取り込む
# - 見出しは "## <段落番号>". 段落番号はチャンク先頭の本文段落から取り,
#   番号のないチャンクは直前の番号を引き継ぐ. 同じ番号が複数チャンクに
#   またがる場合のみ "## <段落番号> (N)" と連番を付ける
# - 段落番号が直前のチャンクより小さくなったら, そこから新しい節として
#   連番を数え直す. 註釈書の冒頭で節ごとに段落番号が 1 から振り直される形
#   (MN 復註の Ganthārambhakathāvaṇṇanā 1-16 の後の Nidānakathāvaṇṇanā 1)
#   で, 後の節の見出しを前の節の続き "1 (11)" にせず "1 (1)" から付ける
#   ためのもの. 節の見出し (構造ブロック) をまたいでも番号が戻らなければ
#   数え直さない (MN 24 復註の 252 のように 1 つの番号が内部見出しを
#   またいで続く形は 1 つの連番のまま)
# - 先頭チャンクに段落番号がない場合 (Dhp-a の vatthu 導入部など, 最初の
#   番号より前に本文がある形) は後続で最初に現れる番号を引き継ぐ
# - [headings] は "チャンク番号:ラベル" のカンマ区切りで見出しラベルを
#   上書きする (例 "1:345-346,4:345-346"). 番号規則で決まらない編集判断
#   (物語導入部や複数偈にまたがる語句註を偈の範囲でラベル付けする等) を
#   組み立て段階で明示するためのもの. 省略時は完全に従来動作
# - --source は原文 XML の URL. 出力 md 先頭の frontmatter
#   (source, generated, updated) に書く. 省略時は source 行なし
# - チャンクごとの Meta ブロックの日付とモデルラベルは, taiyaku.sh が生成時に
#   書いた <workdir>/meta_NN.txt (1 行目 = 日付, 2 行目 = ラベル) があれば
#   それを使い, なければ引数の <date> <model_label> を使う. 日をまたいで
#   分割生成した場合もチャンクごとの生成日が残る. frontmatter の generated は
#   組み立てたチャンクの最も早い日付, updated は最も遅い日付になる
# - frontmatter の models には, 組み立てたチャンクのモデルラベルを重複なく
#   カンマ区切りで 1 行に書く (例 "models: Claude Fable 5.1 High"). チャンクを
#   別のモデルで作り直した md では複数になり, 生成日の早い順に並べる
#   (例 "models: Claude Fable 5 High, Claude Fable 5.1 High"). どのチャンクが
#   どのモデルかは, チャンクごとの Meta ブロックに残る
# - --context は生成時にチャンクへ付けた参照文脈の範囲 (taiyaku.sh の
#   TAIYAKU_CTX の値. none / all / 前後の行数 N). frontmatter の context に書く.
#   省略時は context 行なし. 値は md 全体で 1 つで, 一部のチャンクだけを
#   違う値で生成することは taiyaku.sh が生成の前に止める
# - 全体が揃っていない間 (生成結果のないチャンクがあるか, チャンクの連結が
#   正本 source.txt の全体に届いていない) は frontmatter に
#   status: incomplete を書く. 全体が揃った組み立てでは書かない
# - --excerpt はセクションの一部だけを対訳する場合に付ける. チャンクの連結が
#   正本の全体に届いていなくても未完としない (生成結果のないチャンクが
#   ある場合は --excerpt でも未完とする)
# - --struct は extract_chunks.rb が書き出した構造ブロック一覧 (struct.txt).
#   一致するブロック (数字で始まる subhead "1. Gaṇanavāra" など) を
#   見出し用の段落番号の検出から除外する

args = ARGV.map { |a| a&.dup&.force_encoding("UTF-8") }
source_url = nil
if (i = args.index("--source"))
  args.delete_at(i)
  source_url = args.delete_at(i)
  abort "usage: assemble_md.rb ... --source <url>" unless source_url
end
struct_blocks = []
if (i = args.index("--struct"))
  args.delete_at(i)
  struct_path = args.delete_at(i)
  abort "usage: assemble_md.rb ... --struct <file>" unless struct_path
  struct_blocks = File.read(struct_path, encoding: "UTF-8").split("\n").reject(&:empty?)
end
context = nil
if (i = args.index("--context"))
  args.delete_at(i)
  context = args.delete_at(i)
  abort "usage: assemble_md.rb ... --context <none|all|N>" unless context =~ /\A(none|all|[1-9]\d*)\z/
end
excerpt = !args.delete("--excerpt").nil?
workdir, out_md, date, model_label, headings_spec = args
abort "usage: assemble_md.rb <workdir> <out_md> <date> <model_label> [headings] [--source <url>] [--struct <file>] [--context <none|all|N>] [--excerpt]" unless model_label

overrides = {}
if headings_spec
  headings_spec.split(",").each do |pair|
    i, label = pair.split(":", 2)
    abort "invalid headings spec: #{pair}" unless label && !label.empty? && i =~ /\A\d+\z/
    overrides[i.to_i] = label
  end
end

# チャンク番号の数値順に並べる. 文字列順では 100 チャンク以上のとき
# chunk_100 が chunk_11 より前に来て順序が崩れる (MN 1 復註の 171 チャンクで該当)
chunk_paths = Dir[File.join(workdir, "chunk_*.txt")].sort_by { |p| p[/chunk_(\d+)\.txt\z/, 1].to_i }
gen_paths = chunk_paths.map { |p| p.sub(/chunk_(\d+)\.txt\z/, 'out_\1.md') }
# 生成結果が揃っていないチャンクはスキップして部分組み立てにする
# (長いテキストを数回に分けて生成する運用のため). 欠けを警告する
missing = gen_paths.reject { |p| File.exist?(p) }
abort "no generation outputs in #{workdir}" if missing.size == chunk_paths.size
unless missing.empty?
  warn "WARN: partial assembly, missing #{missing.size}/#{chunk_paths.size}: " +
       missing.map { |p| File.basename(p) }.join(", ")
end

# 先頭チャンクの 1 行目は経題
first = File.read(chunk_paths[0], encoding: "UTF-8")
title, _, = first.partition(/\n\n/)

# チャンクごとの原文ブロック (先頭チャンクは経題行を除く)
bodies = chunk_paths.each_with_index.map do |path, i|
  body = File.read(path, encoding: "UTF-8").chomp
  i.zero? ? body.partition(/\n\n/).last : body
end

# 見出し用の段落番号: チャンク先頭の段落から取り, なければ直前チャンクまでに
# 最後に現れた番号を引き継ぐ (チャンク途中で番号が進む場合があるため,
# チャンク先頭の番号ではなく本文中の最後の番号を引き継ぎ元にする).
# 同じ番号が複数チャンクにまたがる場合のみ連番 (N) を付ける.
# 構造ブロック (--struct) は番号の検出から除外する. チャンク先頭が
# subhead の場合は直後の本文段落から番号を取る
last = nil
paranums = bodies.map do |body|
  paras = body.split(/\n\n/).reject { |b| struct_blocks.include?(b) }
  n = paras.first&.[](/\A(\d+)\./, 1) || last
  nums = paras.map { |b| b[/\A(\d+)\./, 1] }.compact
  last = nums.last || last
  n
end
# 見出しラベルの上書きを適用する (番号の引き継ぎ計算には影響しない)
bad = overrides.keys.reject { |i| (1..paranums.size).cover?(i) }
abort "headings spec: chunk #{bad.join(', ')} not found" unless bad.empty?
paranums = paranums.each_with_index.map { |n, i| overrides[i + 1] || n }

# 先頭チャンクに番号がない場合は後続で最初に現れる番号を引き継ぐ
first_num = paranums.compact.first
abort "paranum not found in any chunk" unless first_num
paranums = paranums.map { |n| n || first_num }
# 連番は節ごとに数える. 番号が直前のチャンクより小さくなったところを
# 節の区切りとする (ヘッダコメント参照). 上書きラベルなど数字でない
# ものは比較しない
section = 0
prev = nil
sections = paranums.map do |n|
  section += 1 if prev && n =~ /\A\d+\z/ && prev =~ /\A\d+\z/ && n.to_i < prev.to_i
  prev = n
  section
end
keys = paranums.zip(sections)
counts = keys.tally
seen = Hash.new(0)
headings = keys.map do |key|
  seen[key] += 1
  counts[key] > 1 ? "#{key[0]} (#{seen[key]})" : key[0]
end

# 生成結果からコードブロックのフェンスと前後の空行を外す
def unfence(s)
  s = s.strip
  if s.start_with?("```")
    lines = s.lines
    lines.shift
    lines.pop while lines.any? && lines.last.strip == "```"
    s = lines.join.strip
  end
  s
end

# チャンクごとの生成日とモデルラベル. taiyaku.sh が生成時に書いた meta_NN.txt が
# あればそれを使い, なければ引数の値を使う (meta_NN.txt のない既存の workdir や
# 手動で生成した out_NN.md は従来どおり引数の日付とラベルになる)
metas = chunk_paths.map do |p|
  meta_path = p.sub(/chunk_(\d+)\.txt\z/, 'meta_\1.txt')
  d, l = File.exist?(meta_path) ? File.read(meta_path, encoding: "UTF-8").split("\n") : []
  [d.to_s.empty? ? date : d, l.to_s.empty? ? model_label : l]
end

# 全体が揃っているかどうか. 生成結果のないチャンクがある場合と, チャンクの
# 連結が正本の全体に届いていない場合 (分割生成で chunkspec がまだ途中まで) は
# 未完とする. セクションの一部だけを対訳する用途 (Dhp-a の vatthu で偈と
# 語句註のみ対訳する場合など) は正本の全体に届かないのが意図どおりのため,
# --excerpt を付けて正本との比較を行わない
source_path = File.join(workdir, "source.txt")
joined = chunk_paths.map { |p| File.read(p, encoding: "UTF-8").chomp }.join("\n\n") + "\n"
covers_source = excerpt || !File.exist?(source_path) || joined == File.read(source_path, encoding: "UTF-8")
incomplete = !missing.empty? || !covers_source

# 先頭にファイル単位のメタ情報 (frontmatter) を置く. updated は改訂時に手動更新する.
# 分割生成で日をまたいだ場合は generated が最初の生成日, updated が最後の
# 生成日になる (日付は YYYY/MM/DD のため文字列の大小で比べられる)
assembled_metas = metas.each_with_index.select { |_, i| File.exist?(gen_paths[i]) }.map(&:first)
dates = assembled_metas.map { |m| m[0] }
# 組み立てたチャンクのモデルラベルを重複なく並べる. 複数ある場合 (一部の
# チャンクを別のモデルで作り直した md) は, そのラベルの最も早い生成日の順.
# 同じ日付どうしはチャンクの順 (sort_by は安定でないため添字を添える)
models = assembled_metas.each_with_index.group_by { |m, _| m[1] }
                        .map { |label, ms| [ms.map { |m, _| m[0] }.min, ms.map(&:last).min, label] }
                        .sort.map(&:last)
out = +"---\n"
out << "source: #{source_url}\n" if source_url
out << "generated: #{dates.min}\n"
out << "updated: #{dates.max}\n"
out << "models: #{models.join(', ')}\n"
out << "context: #{context}\n" if context
out << "status: incomplete\n" if incomplete
out << "---\n"
out << "\n# #{title}\n"
assembled = 0
bodies.each_with_index do |body, i|
  next unless File.exist?(gen_paths[i])
  gen = unfence(File.read(gen_paths[i], encoding: "UTF-8"))
  warn "WARN: #{gen_paths[i]} does not start with '### 対訳'" unless gen.start_with?("### 対訳")
  out << "\n## #{headings[i]}\n\n"
  out << body << "\n\n"
  out << "### Meta\n\n- #{metas[i][0]}\n- #{metas[i][1]}\n\n"
  out << gen << "\n"
  assembled += 1
end

File.write(out_md, out)
puts "wrote #{out_md} (#{out.bytesize} bytes, #{assembled}/#{chunk_paths.size} chunks)"
puts "status: incomplete (全体が揃っていない. 続きを生成して組み立て直すと外れる)" if incomplete
