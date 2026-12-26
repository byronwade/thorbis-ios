#!/usr/bin/env python3
"""Exercise production financial summary functions with small model doubles (no mounted UI)."""
from pathlib import Path
import subprocess
import tempfile
root = Path(__file__).resolve().parents[2]
source = (root / 'Thorbis/Sources/FinancialViews.swift').read_text()
amounts = (root / 'Thorbis/Sources/CustomerDocumentAmounts.swift').read_text()
due = (root / 'Thorbis/Sources/InvoiceDue.swift').read_text()
clamped = source.rindex('extension Int {', 0, source.index('func addingClamped('))
lines = source[clamped:source.index('\n/// Groups documents', source.index('func paperLinesTotal('))]

# Include the production due-day calculation and its balance check. The host's only time
# dependency is a fixed company zone, so the same dates work on every build machine.
def due_source(start, member):
    end = '\n    }'
    return due[due.index(start):due.index(end, due.index(member)) + len(end)]

due_days = due_source('enum InvoiceDue {', 'static func daysLate(')
due_days += '\n' + due_source('    private static func gregorian(', '    func daysLate(now:') + '\n}'
summary = source[source.index('func money('):source.index('\n}', source.index('func invoicesSummary(')) + 2]
helper = amounts[amounts.index('struct CustomerDocumentAmounts:'):amounts.index('\n/// Customer-facing invoice headline')]
template = (root / 'scripts/tests/financial_summary_host.swift').read_text()
with tempfile.TemporaryDirectory(prefix='thorbis-financial-summary-') as d:
    path = Path(d) / 'probe.swift'
    path.write_text(template.replace('// FINANCIAL_SOURCE', '\n'.join((lines, due_days, helper, summary))))
    binary = Path(d) / 'probe'
    subprocess.run(['xcrun', 'swiftc', '-parse-as-library', str(path), '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)
