"""Remove official-only WPF controls before XAML is compiled to BAML."""
import re
import sys
from pathlib import Path
from xml.etree import ElementTree


def local_window(source: str) -> str:
    local = re.sub(r"<!-- official -->.*?<!-- /official -->", "", source, flags=re.S)
    if any(tag in local for tag in ("<!-- official", "<!-- /official", "CloudLogin", "RedeemPro", "UseCloud")):
        raise ValueError("Unmarked or unbalanced official controls")
    ElementTree.fromstring(local)
    return local.replace('Title="Tally Meeting"', 'Title="Tally Meeting Open Source"').replace('Content="设置与账号"', 'Content="设置"')


if __name__ == "__main__":
    output = Path(sys.argv[2])
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(local_window(Path(sys.argv[1]).read_text(encoding="utf-8")), encoding="utf-8")
