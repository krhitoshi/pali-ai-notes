# 対訳中のパーリ再掲行を正本と照合するスクリプト
#
# 使い方:
#   ruby scripts/verify_taiyaku.rb [--struct <file>] <source.txt> <md ファイル...>
#
# --struct は extract_chunks.rb が書き出した構造ブロック一覧 (struct.txt).
# 一致するブロック (数字で始まる subhead "1. Gaṇanavāra" など) を
# 欠番検査の VRI 段落番号の対象から除外する
#
# 対訳の番号付き行 (例 "3. Tena kho pana samayena ...") はパーリ原文の
# 再掲であり, LLM 生成のためドリフトしうる. 各行が正本の連続部分文字列で
# あることを確認し, 一致しない行を要確認として報告する.
#
# 判定は 4 段階:
#   OK         空白を 1 個に集約した上で正本の部分文字列
#   OK-LOOSE   正本の異読注 [ ... ] と出典略号 ( ... 数字 ... ) を除去し,
#              句読点前の空白を詰めても一致. 出典略号は註釈書の
#              "(dī. ni. 1.190)" のような括弧で, 数字を含む括弧のみ対象
#              (再掲時に異読注・出典を省くのは許容されるドリフト)
#   OK-NOSPACE さらに引用符 (‘ ’ と編集表記の " ') と空白をすべて
#              除いても一致. 文字と語順は保たれており, 引用符の省略・変形・
#              …pe… 前後の空白付加・連声の分かち書きなど再掲時の編集的な
#              揺れだけがある状態. ASCII の " (語句引用) と ' (連声分解の
#              pan' ettha など) は対訳の編集表記として許容する.
#              全角の “ ” は編集表記ではなく生成出力の写し崩れのため
#              許容せず NG で検出する
#   NG         いずれにも一致しない (要確認)
#   NG-SECTION 正本全体には一致するが, その行が属するセクション (## 見出し
#              直後の原文ブロック + 経題) には一致しない. 参照文脈付き生成
#              (TAIYAKU_CTX, issue #23) で文脈側の文を誤って訳出した場合や,
#              隣のチャンクの文が混入した場合に出る
#
# あわせて見出しの検査を行う (NG-HEADING):
#   - 見出しは「# 経題」「## <段落番号>」「## <段落番号> (連番)」
#     「### Meta」「### 対訳」のみ (生成が作った余計な見出しの検出).
#     assemble_md.rb の headings 上書きによる範囲形式
#     「## <番号>-<番号>」も許可する (欠番検査では範囲を展開して数える)
#   - 正本に現れる VRI 段落番号がすべて ## 見出しに存在する (欠番の検出.
#     チャンク途中から始まった番号は見出しを持てないため, ここで露見する)
#   - 同一番号 (同一ラベル) の連番 (N) は 1 から始まり連続する. 段落番号が
#     直前の見出しより小さくなったら新しい節として数え直す (assemble_md.rb と
#     同じ規則. 註釈書の冒頭で節ごとに番号が 1 から振り直される形のため)
#   - md の frontmatter に status: incomplete がある間 (分割生成の途中) は,
#     生成済みの最後の番号より後ろの欠番を NG にせず「未完」として表示する

args = ARGV.map { |a| a.dup.force_encoding("UTF-8") }
struct_blocks = []
if (i = args.index("--struct"))
  args.delete_at(i)
  struct_path = args.delete_at(i)
  abort "usage: verify_taiyaku.rb [--struct <file>] <source.txt> <md...>" unless struct_path
  struct_blocks = File.read(struct_path, encoding: "UTF-8").split("\n").reject(&:empty?)
end
source_path, *md_paths = args
abort "usage: verify_taiyaku.rb [--struct <file>] <source.txt> <md...>" if md_paths.empty?

def collapse(s)
  s.gsub(/\s+/, " ").strip
end

# 異読注 [ ... ] と出典略号 ( ...数字... ) を除去する緩和変換.
# 除去で生じた空白や句読点前空白も詰める
def loosen(s)
  s.gsub(/\[[^\]]*\]/, "")
   .gsub(/\([^()]*\d[^()]*\)/, "")
   .gsub(/\s+/, " ")
   .gsub(/ ([,.;?!])/, '\1')
   .strip
end

# 照合用に 3 段階の正規化版をまとめて作る.
# nospace は引用符と空白をすべて除いた版. 文字化けや脱字は残らず検出できる
def prepare(text)
  c = collapse(text)
  l = loosen(c)
  { collapsed: c, loose: l, nospace: l.gsub(/[‘’"']/, "").gsub(/\s/, "") }
end

# 再掲行 pali が正本 src に含まれる段階を返す. 含まれなければ nil
def match_tier(pali, src)
  return :ok if src[:collapsed].include?(pali)
  loose = loosen(pali)
  return :loose if src[:loose].include?(loose)
  return :nospace if src[:nospace].include?(loose.gsub(/[‘’"']/, "").gsub(/\s/, ""))
  nil
end

source = prepare(File.read(source_path, encoding: "UTF-8"))

ng = 0
checked = 0
md_paths.each do |md|
  # セクション (## 見出し) ごとの原文ブロック (見出し直後から ### Meta まで.
  # assemble_md.rb が正本から byte-exact でコピーした部分) を集め, 再掲行が
  # 正本全体には含まれるが自分のセクションの原文にはない場合を NG-SECTION
  # として検出する. 参照文脈付き生成 (TAIYAKU_CTX, issue #23) で文脈側の
  # 文を誤って訳出した場合は正本全体との照合では通ってしまうため.
  # 経題 (# 見出し) は先頭チャンクの訳出対象に含まれるため, 各セクションの
  # 原文に加えて照合する
  title = nil
  body_lines = nil
  in_body = false
  section = nil
  File.read(md, encoding: "UTF-8").each_line.with_index(1) do |line, lineno|
    if line =~ /\A# (.+)/
      title = $1.strip
      next
    end
    if line.start_with?("## ")
      body_lines = []
      in_body = true
      section = nil
      next
    end
    if line.start_with?("### ")
      in_body = false
      next
    end
    if in_body
      body_lines << line
      next
    end
    # 番号付き行 = パーリ再掲行. 見出しや訳文行 (→, *) は対象外
    next unless line =~ /\A(\d+)\.\s+(.+)\z/m
    pali = collapse($2)
    next if pali.empty?
    checked += 1
    tier = match_tier(pali, source)
    if tier.nil?
      ng += 1
      puts "NG #{md}:#{lineno}: #{pali}"
      next
    end
    if body_lines
      section ||= prepare([title, *body_lines].compact.join("\n"))
      unless match_tier(pali, section)
        ng += 1
        puts "NG-SECTION #{md}:#{lineno}: 正本にはあるがこのセクションの原文にない (参照文脈の訳出?): #{pali[0, 60]}"
        next
      end
    end
    case tier
    when :loose then puts "OK-LOOSE #{md}:#{lineno}: #{pali[0, 60]}"
    when :nospace then puts "OK-NOSPACE #{md}:#{lineno}: #{pali[0, 60]}"
    end
  end
end

# 見出しの検査. 正本の段落先頭に現れる VRI 段落番号を期待値とし,
# md の ## 見出しと突き合わせる. 先頭ブロックは経題 ("10. Apaṇṇakasuttaṃ"
# など番号で始まる) のため段落番号の対象から除く. 構造ブロック (--struct)
# の先頭数字は段落番号でないため対象から除く
source_raw = File.read(source_path, encoding: "UTF-8")
expected_nums = source_raw.split(/\r?\n\r?\n/)[1..]
                          .reject { |b| struct_blocks.include?(b.chomp) }
                          .map { |b| b[/\A(\d+)\./, 1] }.compact
md_paths.each do |md|
  seq = Hash.new(0)
  prev_num = nil
  found_nums = []
  File.read(md, encoding: "UTF-8").each_line.with_index(1) do |line, lineno|
    next unless line =~ /\A\#+ /
    heading = line.chomp
    case heading
    when /\A# ./, /\A### (Meta|対訳)\z/
      # 経題と定型見出しは許可
    when /\A## (\d+)(?:-(\d+))?(?: \((\d+)\))?\z/
      n1, n2, k = $1, $2, $3
      if n2 && n2.to_i <= n1.to_i
        ng += 1
        puts "NG-HEADING #{md}:#{lineno}: 範囲が不正: #{heading}"
        next
      end
      # 範囲見出しは含まれる番号をすべて充足したとみなす
      found_nums.concat(n2 ? (n1.to_i..n2.to_i).map(&:to_s) : [n1])
      label = n2 ? "#{n1}-#{n2}" : n1
      # 番号が直前の見出しより小さくなったら節が変わったとみて連番を数え直す
      seq = Hash.new(0) if prev_num && n1.to_i < prev_num
      prev_num = n1.to_i
      seq[label] += 1
      unless (k ? k.to_i : 1) == seq[label]
        ng += 1
        puts "NG-HEADING #{md}:#{lineno}: 連番が不連続: #{heading}"
      end
    else
      ng += 1
      puts "NG-HEADING #{md}:#{lineno}: 想定外の見出し: #{heading}"
    end
  end
  missing = expected_nums - found_nums
  # 分割生成の途中 (assemble_md.rb が frontmatter に status: incomplete を
  # 書いた md) では, 生成済みの最後の番号より後ろの段落番号はまだ生成して
  # いない分のため NG にせず, 未生成として表示する. それより前の欠番は
  # 従来どおり NG にする
  if File.read(md, encoding: "UTF-8").match?(/\A---\n(?:[^\n]*\n)*?status: incomplete\n(?:[^\n]*\n)*?---\n/)
    last_found = found_nums.map(&:to_i).max || 0
    pending, missing = missing.partition { |n| n.to_i > last_found }
    if pending.empty?
      puts "未完 #{md}: status: incomplete (生成済みの最後の番号より後ろに未生成の段落番号はない)"
    else
      puts "未完 #{md}: status: incomplete. 未生成の段落番号: #{pending.first}-#{pending.last} (#{pending.size} 個)"
    end
  end
  unless missing.empty?
    ng += 1
    puts "NG-HEADING #{md}: ## 見出しにない段落番号: #{missing.join(', ')}"
  end
end

puts "checked #{checked} lines, NG #{ng}"
exit(ng.zero? ? 0 : 1)
