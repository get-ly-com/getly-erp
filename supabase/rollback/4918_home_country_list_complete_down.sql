-- Undo 4918: remove the rows it added, unless a company already uses one as a country.
delete from core.country_packs c
where c.code in ('AD','AF','AG','AL','AM','AO','AW','BA','BB','BF','BI','BJ','BM','BN','BS','BT','BY','BZ','CD','CF','CG',
  'CU','CV','CW','DJ','DM','ER','FJ','FM','FO','GA','GD','GG','GI','GL','GM','GN','GQ','GW','GY','HN','HT','IM','IR','JE',
  'KG','KI','KM','KN','KP','KY','LA','LC','LI','LR','LS','LY','MC','MD','ME','MG','MH','MK','ML','MM','MO','MR','MV','MW',
  'MZ','NC','NE','NI','NR','PF','PG','PR','PS','PW','RE','RU','SB','SC','SD','SL','SM','SO','SR','SS','ST','SV','SY','SZ',
  'TD','TG','TJ','TL','TM','TO','TV','VA','VC','VE','VG','VU','WS','XK','YE','ZW')
  and not exists (select 1 from core.tenant_countries t where t.country = c.code);
