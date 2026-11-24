import json
src=json.load(open('in/specialized_26.space_economy.space_launch_services.json',encoding='utf-8'))
out=[]
for r in src:
    k=r['key']
    if k.startswith('send_'):
        if k=='send_debris_and_insurance':
            out.append({"key":"send_agency_partner_agreements","body":{"body":"Hello {name},\n\nHere are the details of your agency and instrument partner agreements with us:\n\nPartner: {f:partner}\nAgreement: {f:agreement}\nInstrument or contribution: {f:instrument}\nValue: {f:value}\nEnd on: {f:end_on}\n\nIf anything is not right, reply to this email and we will put it right.\n\n{company}","subject":"Your agency and instrument partner agreements details from {company}"},"kind":"email","title":"Send: agency and instrument partner agreements","module_key":"crm"})
        continue
    if k=='trade_faq':
        r['body']['replies']=["When is the next mission? See [your mission schedule].","What if the mission is delayed? Terms for delays are set in the agreement.","What does a mission partnership cost? It depends on scope, volumes and timeline. After a short call we send a written quote for your case. Typical starting points: [your pricing guide].","How quickly will we hear back? We reply [within 1 working day]. We serve [your area or regions served] and can meet in person or online."]
    if k=='trade_welcome':
        r['body']={"body":"Hello {name},\n\nFor research groups, companies and agencies with a payload or experiment. Book a call about mission partnerships.\n\nWhat you get with us:\n- Payload slots: Options on upcoming missions.\n- Interface support: Mechanical, power and data interfaces explained.\n- Mission ops: Data returned to your team.\n- Clear terms: Costs and schedules agreed up front.\n\nReply any time if you have a question.\n\n{company}","subject":"Fly your experiment beyond Earth orbit"}
    out.append(r)
json.dump(out,open('in/specialized_26.space_economy.space_exploration.json','w',encoding='utf-8'),ensure_ascii=False,separators=(',',':'))
print(len(out))
