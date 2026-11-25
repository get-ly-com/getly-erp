import json
import os
import hashlib

base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
os.chdir(base_dir)

# Function to compute hash of JSON file
def get_file_hash(filepath):
    with open(filepath, "rb") as f:
        return hashlib.md5(f.read()).hexdigest()

# Load verification map
with open("work/government_23/verification_map.json", "r") as f:
    verification_map = json.load(f)

# Create a list of load commands to execute
load_commands = []

for code in sorted(verification_map.keys()):
    out_path = f"out/{code}.json"
    
    with open(out_path, "r", encoding="utf-8") as f:
        json_content = f.read()
    
    file_hash = get_file_hash(out_path)
    expected_rows = verification_map[code]
    
    # Create the SQL query
    query = f"select core.load_written_templates(''{code}'', $tpl${json_content}$tpl$::jsonb);"
    
    load_commands.append({
        "code": code,
        "query": query,
        "expected_rows": expected_rows,
        "file_hash": file_hash
    })

# Save load commands
with open("work/government_23/load_commands.json", "w", encoding="utf-8") as f:
    json.dump(load_commands, f, indent=2)

print(f"Prepared {len(load_commands)} load commands")
print("Sample command:")
print(load_commands[0]["query"][:200] + "...")
