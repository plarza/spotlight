"""Check the launcher's first result after background results arrive, without showing a window."""
import os
from pathlib import Path
import subprocess
import tempfile

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory).resolve()
    files = root / 'files'
    for name in ['Papers/oscarwylee.json', 'Trips/Lisbon/Ticket.pdf', 'Projects/Code/Schema.swift',
                 'Projects/Code/Lisbon.txt', 'Projects/Code/Calculator notes.txt']:
        path = files / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text('harbour timetable')
    cases = {
        'osc': 'oscarwylee.json',
        'ticket lisbon': 'Ticket.pdf',
        'lisbon ticket': 'Ticket.pdf',
        'shcema': 'Schema.swift',
        'folder lisbon': 'Lisbon',
        'open schema': 'Schema.swift',
        'calculator': 'Calculator',
        'calcluator': 'Calculator',
    }
    result = subprocess.run(['Lab/quiet.sh', '.', '--query', *cases],
                            env=dict(os.environ, SPOTLIGHT_LAB=str(root / 'data'), SPOTLIGHT_LAB_FILES=str(files)),
                            text=True, stdout=subprocess.PIPE, check=True, timeout=32)
    answers = {}
    for block in result.stdout.split('» ')[1:]:
        query, *rows = block.splitlines()
        titles = [row.strip()[2:].split(' — ')[0].strip() for row in rows if row.startswith(('    - ', '    = '))]
        answers[query] = titles
        assert sum(title.startswith('Search files for') for title in titles) <= 1, block
    for query, expected in cases.items():
        assert answers.get(query, [])[:1] == [expected], (query, expected, answers.get(query))
        print(f'ok    {query} → {expected}')
