"""Polyphonic characters read by their meaning (2026-10-16). Words that came
without a reading were read character by character, and a polyphonic
character could take a reading its word does not have: 长篇大论 zhang,
角色扮演 jiao, 还原酶 hai, 繁花似锦 shi, 佛罗里达 fu; idioms even kept the
wrong reading beside the right one and above it (讨价还价 haijia 661 beside
huanjia 505, 地理学 delixue 716 beside dilixue 320). pinyin_overrides.tsv
gives each such word one reading, the one its neighbouring words and its
phrase give: chang or zhang by meaning, 似 si except in 似的, 佛 fo except in
仿佛. Words read both ways keep both (明朝, 睡着, 总长), and so do words whose
references misled (了不起, 势在必得, 三人行). Each variant has its own file
(pinyin_overrides.sc.tsv and .tc.tsv, 2026-11-02): the traditional 合著 is also
the simplified 合着 and keeps hezhe beside hezhu."""
import io
from pathlib import Path
import sys
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import build_external_cedict as builder
from test_daily_whitespace_phrases import read_rows

OVERRIDES = {variant: ROOT / f"manifests/pinyin_overrides.{variant}.tsv" for variant in ("sc", "tc")}
HEADER = "# Polyphonic characters by their meaning, 2026-10-16:"
# (variant, text, readings it must have and no other)
SAMPLES = (
    ("sc", "单独", {"dandu"}),
    ("tc", "單獨", {"dandu"}),
    ("sc", "单县", {"shanxian"}),
    ("tc", "單縣", {"shanxian"}),
    ("sc", "单姓", {"danxing", "shanxing"}),
    ("sc", "单于", {"chanyu"}),
    ("tc", "單于", {"chanyu"}),
    ("sc", "单阏", {"chanyan", "chanye"}),
    ("tc", "單閼", {"chanyan", "chanye"}),
    ("sc", "老上单于", {"laoshangchanyu"}),
    ("tc", "老上單于", {"laoshangchanyu"}),
    ("sc", "单县羊肉汤", {"shanxianyangroutang"}),
    ("tc", "單縣羊肉湯", {"shanxianyangroutang"}),
    ("sc", "长篇大论", {"changpiandalun"}),
    ("sc", "夜长梦多", {"yechangmengduo"}),
    ("sc", "好景不长", {"haojingbuchang"}),
    ("sc", "灵长", {"lingzhang"}),
    ("sc", "角色扮演", {"juesebanyan"}),
    ("sc", "还原酶", {"huanyuanmei"}),
    ("sc", "讨价还价", {"taojiahuanjia"}),
    ("sc", "慢性阻塞性肺疾病", {"manxingzusexingfeijibing"}),
    ("sc", "断点调试", {"duandiantiaoshi"}),
    ("sc", "风调雨顺", {"fengtiaoyushun"}),
    ("sc", "地理学", {"dilixue"}),
    ("sc", "花园地毯", {"huayuanditan"}),
    ("sc", "光阴似箭", {"guangyinsijian"}),
    ("sc", "佛罗里达", {"foluolida"}),
    ("sc", "人参养荣丸", {"renshenyangrongwan"}),
    ("sc", "卷土重来", {"juantuchonglai"}),
    ("sc", "一模一样", {"yimuyiyang"}),
    ("sc", "朝三暮四", {"zhaosanmusi"}),
    ("tc", "長篇大論", {"changpiandalun"}),
    ("tc", "討價還價", {"taojiahuanjia"}),
    ("tc", "光陰似箭", {"guangyinsijian"}),
    ("sc", "合著", {"hezhu"}),
    ("tc", "合著", {"hezhu", "hezhe"}),
    # left alone
    ("sc", "似的", {"shide"}),
    ("sc", "仿佛", {"fangfu", "pangfu"}),
    ("sc", "了不起", {"liaobuqi"}),
    ("sc", "长记性", {"zhangjixing"}),
    ("sc", "东家长西家短", {"dongjiachangxijiaduan"}),
    ("sc", "总长", {"zongzhang", "zongchang"}),
    ("sc", "明朝", {"mingchao", "mingzhao"}),
    ("sc", "睡着", {"shuizhao", "shuizhe"}),
    ("sc", "满满地", {"manmande"}),
)


def section(variant):
    """(text, pinyin) rows of the section of a variant's overrides."""
    rows, inside = [], False
    for line in OVERRIDES[variant].read_text(encoding="utf-8").splitlines():
        if line.startswith(HEADER):
            inside = True
            continue
        if inside and not line:
            break
        if inside and not line.startswith("#"):
            rows.append(tuple(line.split("\t")[:2]))
    return rows


class PolyphoneReadingTests(unittest.TestCase):
    def test_dictionary_readings_use_the_mandarin_syllables_of_each_glyph(self):
        readings = "\n".join((
            "U+5355\tkXHC1983\t0117.101:chán 0207.101:dān 0999.091:shàn",
            "U+55AE\tkSMSZD2003Readings\tdān粵daan1 shàn,chán粵sin6,sim4",
            "U+55AE\tkHanyuPinyin\t10654.060:dān,dǎn,chán,shàn,zhàn,tán",
            "U+7EFF\tkTGHZ2013\t228.010:lu\u0308\u0300 227.140:lù",
            "U+884C\tkXHC1983\t0450.080:háng 0450.081:hàng",
            "U+544E\tkSMSZD2003Readings\tyīngchǐ粵cek3",
        ))
        archive = io.BytesIO()
        with zipfile.ZipFile(archive, "w") as data:
            data.writestr("Unihan_Readings.txt", readings)
        modern = builder._load_unihan_dictionary_readings(archive.getvalue())
        self.assertEqual({"chan", "dan", "shan"}, modern["单"])
        self.assertEqual(modern["单"], modern["單"])
        self.assertEqual({"lv", "lu"}, modern["绿"])
        self.assertEqual({"hang"}, modern["行"])
        self.assertFalse(modern.get("呎"))

    def test_missing_readings_supplement_existing_characters_only(self):
        mapping = {("dan", "单"): 1000, ("shan", "单"): 45, ("qi", "荠"): 2,
                   ("ji", "及"): 350, ("dandu", "单独"): 600}
        modern = {"单": {"dan", "shan", "chan"}, "單": {"dan", "shan", "chan"}}
        fallback = {"单": {"tan"}, "荠": {"qi", "ji", "badsyllable"}}
        expected = {**mapping, ("chan", "单"): 280, ("ji", "荠"): 1}
        self.assertEqual(2, builder._add_standalone_readings(mapping, modern, fallback))
        self.assertEqual(expected, mapping)
        self.assertEqual(0, builder._add_standalone_readings(mapping, modern, fallback))

    def test_generated_standalone_readings(self):
        cases = (
            ("单", "單", "dan shan chan"), ("行", "行", "xing hang heng"),
            ("重", "重", "zhong chong"), ("乐", "樂", "le yue"), ("长", "長", "chang zhang"),
            ("还", "還", "hai huan"), ("厦", "廈", "sha xia"), ("解", "解", "jie xie"),
            ("仇", "仇", "chou qiu"), ("差", "差", "cha chai ci"), ("缪", "繆", "miu mou miao"),
            ("参", "參", "can cen shen"), ("绿", "綠", "lv lu"), ("哦", "哦", "o e"),
        )
        for index, variant in enumerate(("sc", "tc")):
            rows = read_rows(f"dict_unihan_{variant}.txt")
            for case in cases:
                ch = case[index]
                found = {pinyin for pinyin, text in rows if text == ch}
                if ch in {"单", "單"}:
                    self.assertEqual(set(case[2].split()), found)
                else:
                    self.assertTrue(set(case[2].split()) <= found, (variant, ch, found))

    def test_overrides_load(self):
        overrides = dict(zip(("sc", "tc"), builder._load_variant_pinyin_overrides(OVERRIDES["sc"])))
        for variant in ("sc", "tc"):
            rows = section(variant)
            self.assertGreater(len(rows), 3000)
            self.assertEqual(len(rows), len({text for text, _pinyin in rows}))
            for text, pinyin in rows:
                self.assertEqual(builder._normalize_explicit_pinyin(pinyin), overrides[variant][text])

    def test_generated_rows_follow_the_overrides(self):
        for variant in ("sc", "tc"):
            wanted = {text: pinyin.replace("'", "") for text, pinyin in section(variant)}
            for pinyin, text in read_rows(f"dict_clean_{variant}.txt"):
                if text in wanted:
                    self.assertEqual(wanted[text], pinyin.replace("'", ""), (pinyin, text))

    def test_samples(self):
        for variant in ("sc", "tc"):
            expected = {text: readings for script, text, readings in SAMPLES if script == variant}
            found = {text: set() for text in expected}
            for pinyin, text in read_rows(f"dict_clean_{variant}.txt"):
                if text in found:
                    found[text].add(pinyin.replace("'", ""))
            self.assertEqual(expected, found)


if __name__ == "__main__":
    unittest.main()
