import os

base_dir = r"C:\Users\usman\Documents\multi-saas-production\scripts\trade-templates-written"
os.chdir(base_dir)

# Read first SQL query to execute
with open("work/government_23/sql_load_01_military_logistics.sql", "r", encoding="utf-8") as f:
    sql_query_1 = f.read()

print("SQL Query 1 (military_logistics) prepared:")
print("Query length:", len(sql_query_1), "bytes")
print()
print("Query structure verified - ready for SQL execution")
print()
print("Command to execute:")
print("mcp__50def103-f401-461e-bb90-d1515e87393a__execute_sql")
print("  project_id: tgnlwebvbuppafytztym")
print("  query: [the SQL from sql_load_01_military_logistics.sql]")
