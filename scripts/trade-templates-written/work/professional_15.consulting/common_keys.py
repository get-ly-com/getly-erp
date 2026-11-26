H=["invoice_sent","receipt","reminder_1","reminder_2","reminder_final","common"]
M=["auto_reply","renewal_due","birthday","review_ask"]
T=["welcome","win_back","thank_you_sms","first_touch","follow_up","newsletter","offer","offer_sms","deadline","pack_message","quote_follow","quote_sent","confirmed","no_show","recall","reminder","reminder_24h","reminder_2h"]
def faq(r): return {"key":"trade_faq","body":{"replies":r},"kind":"canned","title":"Answers to common questions","module_key":"chat"}
def tw(body,subj): return {"key":"trade_welcome","body":{"body":body,"subject":subj},"kind":"email","title":"Welcome, in your words","module_key":"crm"}
