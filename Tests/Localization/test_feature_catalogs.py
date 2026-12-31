import contextlib
import io
import json
from pathlib import Path
import tempfile
import unittest
from check_feature_catalogs import CATALOGS, ROOT, formats, main, unique_pairs


class CatalogGateTests(unittest.TestCase):
    def mutate(self, rel, key, lang, change):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            for path in CATALOGS:
                (root / path).parent.mkdir(parents=True, exist_ok=True)
                data = json.loads((ROOT / path).read_text(encoding="utf-8"))
                if path == rel:
                    change(data["strings"][key]["localizations"], lang)
                (root / path).write_text(json.dumps(data), encoding="utf-8")
            with contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
                return main(root)

    def test_formatter_supports_positional_reordering(self):
        self.assertEqual(formats("%@ / %lld"), formats("%2$lld : %1$@"))
        self.assertNotEqual(formats("%@ / %lld"), formats("%lld : %@"))
        self.assertNotEqual(formats("%lld"), formats("%d"))
        self.assertNotEqual(formats("%%"), formats("%@"))

    def test_duplicate_json_key_rejected(self):
        with self.assertRaises(ValueError):
            json.loads('{"strings": {}, "strings": {}}', object_pairs_hook=unique_pairs)

    def test_missing_locale(self):
        self.assertEqual(self.mutate(CATALOGS[0], "Tasks", "fr", lambda loc, lang: loc.pop(lang)), 1)

    def test_english_fallback_is_not_completion(self):
        self.assertEqual(self.mutate(CATALOGS[0], "Tasks", "de",
            lambda loc, lang: loc[lang]["stringUnit"].update(value="Tasks")), 1)

    def test_retained_placeholder_type(self):
        self.assertEqual(self.mutate(CATALOGS[0], "%@ bytes", "ar",
            lambda loc, lang: loc[lang]["stringUnit"].update(value="%lld بايت")), 1)

    def test_named_identifier(self):
        self.assertEqual(self.mutate("Feather/Resources/ExternalDocuments.xcstrings", "document.pkcs12", "es",
            lambda loc, lang: loc[lang]["stringUnit"].update(value="Formato no compatible.")), 1)

    def test_store_recovery_translation_is_required(self):
        self.assertEqual(self.mutate("Feather/Resources/StoreStartup.xcstrings", "Library unavailable", "fr",
            lambda loc, lang: loc.pop(lang)), 1)

    def test_product_terms_allow_common_spelling(self):
        self.assertEqual(self.mutate(CATALOGS[0], "Installation", "fr",
            lambda loc, lang: loc[lang]["stringUnit"].update(value="Installation")), 0)

if __name__ == "__main__":
    unittest.main()
