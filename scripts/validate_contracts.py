import json, sys, pathlib
from jsonschema import Draft202012Validator
from referencing import Registry, Resource
root = pathlib.Path(sys.argv[1])
schemas = {p.name: json.load(open(p)) for p in (root/'v0').glob('*.schema.json')}
reg = Registry()
for name, s in schemas.items():
    Draft202012Validator.check_schema(s)
    r = Resource.from_contents(s)
    reg = reg.with_resource(s['$id'], r)
print('schemas ok:', sorted(schemas))
def v(schema_name, inst):
    return Draft202012Validator(schemas[schema_name], registry=reg, format_checker=Draft202012Validator.FORMAT_CHECKER)
fail = 0
for ex in sorted((root/'examples').glob('*.json')):
    data = json.load(open(ex))
    sname = data.pop('$schema').split('/')[-1]
    expect_valid = not ex.name.startswith('invalid-')
    errs = list(v(sname, data).iter_errors(data))
    ok = (not errs) == expect_valid
    fail += not ok
    print(('PASS' if ok else 'FAIL'), ex.name, '' if ok else [e.message[:120] for e in errs][:3])
rr = json.load(open(root/'v0'/'risk-rules.v0.json')); rr.pop('$schema')
e = list(v('risk-rules.schema.json', rr).iter_errors(rr)); print('risk-rules.v0.json', 'PASS' if not e else e[0].message); fail += bool(e)
# semantic check: argumentRoles keys == input.properties keys
for ex in (root/'examples').glob('tool-*.json'):
    d = json.load(open(ex))
    if set(d['argumentRoles']) != set(d['input']['properties']):
        print('FAIL roles mismatch', ex.name); fail += 1
sys.exit(1 if fail else 0)
