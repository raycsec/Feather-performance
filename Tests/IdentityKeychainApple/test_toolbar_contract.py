"""Lightweight wiring checks ahead of the actual, independent iPhoneOS/NimbleViews compile."""
from pathlib import Path
import re
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "Feather/Views/Settings/Certificates/CertificatesAddView.swift"


def items(text):
    code = re.sub(r"//[^\n]*", "", text)
    return re.sub(r"\s+", "", code.split(".toolbar {", 1)[1].split("#if", 1)[0])


class RealImportToolbarWiring(unittest.TestCase):
    def test_cancel_uses_shipped_disabled_initializer_and_action_guard(self):
        bar = items(SOURCE.read_text())
        self.assertIn('NBToolbarButton(.localized("Cancel"),systemImage:"xmark",style:.icon,placement:.cancellationAction,isDisabled:!_interaction.canCancel){guard_interaction.requestCancel()else{return}dismiss()}', bar)
        self.assertNotIn(".disabled(", bar)  # ToolbarContent is not a View.

    def test_checked_in_nimble_api_applies_disable_to_the_inner_button(self):
        paths = list((ROOT / "NimbleKit/Sources").rglob("*.swift"))
        sources = [p.read_text() for p in paths if "public struct NBToolbarButton:" in p.read_text()]
        self.assertEqual(len(sources), 1)
        compact = re.sub(r"\s+", "", sources[0])
        for declaration in ("structNBToolbarButton:ToolbarContent", "systemImage:String=", "isDisabled:Bool=false",
                            "self._isDisabled=isDisabled", ".disabled(_isDisabled)"):
            self.assertIn(declaration, compact)

    def test_save_still_requires_both_sources_and_a_unique_ticket(self):
        src = SOURCE.read_text()
        self.assertIn('placement:.confirmationAction,isDisabled:saveButtonDisabled){_saveCertificate()}', items(src))
        for required in ("_interaction.saving || _p12URL == nil || _provisionURL == nil", "let ticket = _interaction.begin() else { return }",
                         "guard _interaction.finish(ticket) else { return }", ".interactiveDismissDisabled(_interaction.saving)"):
            self.assertIn(required, src)


if __name__ == "__main__":
    unittest.main()
