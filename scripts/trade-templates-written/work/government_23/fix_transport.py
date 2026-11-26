import json
import os

base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
trans_code = "government_23.public_services.public_transportation"
out_path = os.path.join(base_dir, "out", f"{trans_code}.json")

# Load and fix
with open(out_path, "r", encoding="utf-8") as f:
    data = json.load(f)

# Fix the accessibility template
for t in data:
    if t.get("key") == "send_accessibility_requests":
        body = t.get("body", {}).get("body", "")
        if "Journeys" in body:
            body = body.replace("Journeys: {f:journeys}", "Trips: {f:journeys}")
        t["body"]["body"] = body

# Save
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(data, f, ensure_ascii=False)

print("Fixed public_transportation template")
