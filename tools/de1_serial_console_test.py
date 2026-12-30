#!/usr/bin/env python3

import sys
import unittest
from unittest import mock

with mock.patch.dict(sys.modules, {"serial": mock.MagicMock()}):
    import de1_serial_console


class ParseStateTest(unittest.TestCase):
    def test_names_the_pump_and_front_switch_substates(self):
        for raw, name in {
            21: "pumpZeroing",
            217: "errorNoAC",
            218: "errorPumpZero",
            219: "errorPumpNeedsCalibration",
            220: "errorFrontSwitchOff",
            221: "errorPumpFault",
            222: "errorPumpSilent",
        }.items():
            with self.subTest(raw=raw):
                self.assertEqual(
                    de1_serial_console.parse_state(bytes([0x02, raw])),
                    f"state=0x02 (idle)  sub=0x{raw:02X} ({name})",
                )

    def test_an_unknown_substate_stays_a_question_mark(self):
        self.assertIn("sub=0xDF (?)", de1_serial_console.parse_state(b"\x02\xdf"))


if __name__ == "__main__":
    unittest.main()
