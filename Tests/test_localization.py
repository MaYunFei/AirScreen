import pathlib, re, subprocess, json
root=pathlib.Path(__file__).resolve().parents[1]
catalogs={}
for path in (root/'Resources').glob('*.lproj/Localizable.strings'):
 catalogs[path.parent.name]=json.loads(subprocess.check_output(['plutil','-convert','json','-o','-',str(path)]))
base=catalogs['zh-Hans.lproj']
for lang,table in catalogs.items():
 assert table.keys()==base.keys(),lang
 for key,value in table.items():
  assert value and value.count('%@')==key.count('%@'),(lang,key)
for path in (root/'Sources').rglob('*.swift'):
 for key in re.findall(r'(?:L|NSLocalizedString)\("([^"\n]*)"',path.read_text()):
  assert key in base,(path,key)
print(f'PASS {len(catalogs)} catalogs, {len(base)} keys, source coverage and format placeholders')
