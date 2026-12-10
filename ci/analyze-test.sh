#!/usr/bin/env bash
# =============================================================================
#  E0-приёмка ES 9.4.0 (трек E): проверяем, что русская морфология (форк nickyat)
#  и ICU-транслитерация работают ЭКВИВАЛЕНТНО legacy-анализаторам ES 1.5.2.
#
#  Создаёт временный индекс e0-analyze-test с analysis-блоком, скопированным из
#  legacy essearch/admin.py (index_ru/search_ru + Ё->Е char_filter, my_analyzer
#  с icu_transform Latin<->Cyrillic), гоняет _analyze-проверки, удаляет индекс.
#
#  Запуск: ci/analyze-test.sh http://127.0.0.1:9200
#  Выход: 0 = все PASS.
# =============================================================================
set -u
ES="${1:?укажи адрес ES, напр. http://127.0.0.1:9200}"
IDX="e0-analyze-test"
pass=0; fail=0

say()  { printf '\n== %s ==\n' "$*"; }
jqget(){ python3 -c "import json,sys; d=json.load(sys.stdin); print(' '.join(t['token'] for t in d.get('tokens',[])))"; }

check_tokens() { # name analyzer text expected_substr
  local name="$1" an="$2" text="$3" want="$4"
  local got
  got=$(curl -s -m15 "$ES/$IDX/_analyze" -H 'Content-Type: application/json' \
        -d "{\"analyzer\":\"$an\",\"text\":\"$text\"}" | jqget)
  if printf '%s' "$got" | grep -q "$want"; then
    printf '  PASS  %-28s %-14s "%s" -> [%s]\n' "$name" "$an" "$text" "$got"; pass=$((pass+1))
  else
    printf '  FAIL  %-28s %-14s "%s" -> [%s] (ждали токен: %s)\n' "$name" "$an" "$text" "$got" "$want"; fail=$((fail+1))
  fi
}

say "Кластер"
curl -s -m10 "$ES" | python3 -c "import json,sys; d=json.load(sys.stdin); print('  версия:', d['version']['number'], 'lucene:', d['version']['lucene_version'])" || { echo "ES недоступен: $ES"; exit 1; }
echo '  плагины:'; curl -s "$ES/_cat/plugins?h=component,version" | sed 's/^/    /'

say "Создание индекса с legacy-анализаторами (essearch/admin.py)"
curl -s -X DELETE "$ES/$IDX" >/dev/null
curl -s -X PUT "$ES/$IDX" -H 'Content-Type: application/json' -d '{
  "settings": {
    "number_of_shards": 1, "number_of_replicas": 0,
    "analysis": {
      "char_filter": { "yo_filter": { "type": "mapping", "mappings": ["Ё=>Е", "ё=>е"] } },
      "filter": {
        "stopwords_ru": { "type": "stop", "stopwords": "_russian_" },
        "custom_word_delimiter": {
          "type": "word_delimiter_graph",
          "generate_word_parts": true, "generate_number_parts": true,
          "catenate_all": true, "preserve_original": true
        },
        "lct_filter1": { "type": "icu_transform", "id": "Latin-Cyrillic" },
        "lct_filter2": { "type": "icu_transform", "id": "Cyrillic-Latin" }
      },
      "analyzer": {
        "index_ru": {
          "type": "custom", "tokenizer": "standard", "char_filter": ["yo_filter"],
          "filter": ["stopwords_ru", "custom_word_delimiter", "lowercase",
                     "russian_morphology", "english_morphology"]
        },
        "my_analyzer":   { "type": "custom", "tokenizer": "standard",
                           "filter": ["lowercase", "asciifolding", "lct_filter1"] },
        "my_analyzer_n": { "type": "custom", "tokenizer": "standard",
                           "filter": ["lowercase", "asciifolding", "lct_filter2"] }
      }
    }
  }
}' | python3 -c "import json,sys; d=json.load(sys.stdin); print('  acknowledged:', d.get('acknowledged', d))"

say "Русская морфология (лемматизация словоформ)"
check_tokens ru-elka        index_ru "ёлочка"        "елочк"
check_tokens ru-elka-forms  index_ru "ёлками"        "елк"
check_tokens ru-tea         index_ru "чаёв"          "чай"
check_tokens ru-run         index_ru "бежали"        "бежать"
check_tokens ru-price       index_ru "насосы"        "насос"
check_tokens ru-stop        index_ru "и в на посуда" "посуд"
check_tokens en-morph       index_ru "pumps"         "pump"

say "word_delimiter + числа (артикулы)"
check_tokens art-split      index_ru "ph-метр HI98103" "hi98103"

say "ICU Latin<->Cyrillic (my_analyzer / my_analyzer_n)"
check_tokens icu-lat2cyr    my_analyzer   "hanna"   "ханна"
check_tokens icu-cyr2lat    my_analyzer_n "ханна"   "khanna\|hanna"

say "Уборка"
curl -s -X DELETE "$ES/$IDX" >/dev/null && echo '  индекс удалён'

echo
echo "Итог: PASS=$pass FAIL=$fail"
[ "$fail" = 0 ]
