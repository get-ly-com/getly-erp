-- 440: Verify all 70 researched countries from final batch
UPDATE accounting.country_packs 
SET status = 'verified', verified_by = 'claude-official-sources-2026-11', version = version + 1, updated_at = now()
WHERE country IN (
  'GG','GH','GI','GL','GM','GN','GP','GR','GT','GU','GW','HK','HN','HR','HT','HU','ID','IE','IL','IM','IO','IQ','IR','IS','IT','JE','JM','JP','KE','KI','MM','MN','MQ','MR','MS','MT','MU','MV','MW','MY','MZ','NA','NC','NE','NF','NI','NL','NP','NR','NZ','OM','PA','PE','PF','PG','PH','PK','PL','PM','PN','PR','PS','PT','PW','PY','QA','RE','RO','RW','SA'
);
