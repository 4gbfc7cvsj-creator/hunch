#!/usr/bin/env python3
"""Writes eval/tone/cases-confirm.jsonl: fresh threads for the R confirmation round (job 77), written after the
wording round and never used to pick a wording. Mostly mixed registers (where R helped), plus same-register guards.
Synthetic, stand-in names only (the writer is Alex Morgan)."""
import json, pathlib

C = []
def chat(id, group, expect, app, lines, before, category="Chats"):
    C.append(dict(id=id, group=group, expect=expect, category=category, app=app, surface="chat", domain=None,
                  screen="\n".join(f"{w}: {t}" for w, t in lines), before=before))
def mail(id, group, expect, msgs, before, subject, category="Work"):
    body = "\n\n".join(f"From: {s}\nTo: {t}\nDate: {d}\n\n{b}" for s, t, d, b in msgs)
    C.append(dict(id=id, group=group, expect=expect, category=category, app="Google Chrome", surface="email",
                  domain="mail.google.com", screen=f"Subject: {subject}\n\n" + body, before=before))

G1, G2 = "theirs-casual-mine-formal", "theirs-formal-mine-casual"
# --- the other side casual, Alex formal
mail("xa-01", G1, "formal", [
    ("Alex Morgan", "Kayla Reed", "Mon, Nov 17", "Dear Ms. Reed,\n\nThank you for choosing Harbor Tutoring. Your son's first session is scheduled for Tuesday at 4:00 PM. Please let me know if you have any questions.\n\nKind regards,\nAlex Morgan"),
    ("Kayla Reed", "Alex Morgan", "Mon, Nov 17", "yay thank u!! he's kinda nervous lol. does he need to bring anything??")], "He ", "First session")
chat("xa-02", G1, "formal", "Messages", [
    ("Me", "Good afternoon, Mr. Diaz. This is Alex Morgan from Westlake Property Management. Your lease renewal documents are ready for signature."),
    ("Them", "oh sweet thx man"),
    ("Them", "can i just sign online or do i gotta come in")], "You ")
mail("xa-03", G1, "formal", [
    ("Alex Morgan", "Brandon Cole", "Wed, Nov 12", "Dear Brandon,\n\nThank you for applying for the Data Analyst position. We would like to invite you to a phone interview next week. Please share a few times that suit you.\n\nBest regards,\nAlex Morgan\nTalent Acquisition, Northwind"),
    ("Brandon Cole", "Alex Morgan", "Wed, Nov 12", "omg yesss thank you!! literally any time works lol, mornings r best tho")], "Thank ", "Phone interview")
chat("xa-04", G1, "formal", "WhatsApp", [
    ("Me", "Hello, this is Alex Morgan from Pinecrest Clinic. We have an opening tomorrow at 11:15 AM for your follow-up visit. Would you like to take it?"),
    ("Them", "ya def!! ty"),
    ("Them", "should i still not eat before or is that just for the first one")], "For ")
mail("xa-05", G1, "formal", [
    ("Alex Morgan", "Tyler Grant", "Fri, Nov 14", "Hello Tyler,\n\nI am writing to confirm that your refund of $84.50 has been processed. It should appear on your statement within five business days.\n\nSincerely,\nAlex Morgan\nCustomer Care, Brightline"),
    ("Tyler Grant", "Alex Morgan", "Fri, Nov 14", "ayy appreciate it 🙏 also the replacement still hasnt shipped lol any idea when?")], "I ", "Your refund")
chat("xa-06", G1, "formal", "Messages", [
    ("Me", "Good morning, this is Alex Morgan from Lakeview Elementary. Your daughter's field trip form is still missing a signature. Could you send it with her tomorrow?"),
    ("Them", "omg sorry!! totally slipped my mind 😅"),
    ("Them", "can i just sign a pic and text it to u?")], "Unfortunately ")
mail("xa-07", G1, "formal", [
    ("Alex Morgan", "Jamie Fox", "Tue, Nov 11", "Dear Jamie,\n\nThank you for your interest in volunteering at the Riverside Food Bank. Orientation takes place on Saturday, November 22, at 9:00 AM.\n\nWarm regards,\nAlex Morgan\nVolunteer Coordinator"),
    ("Jamie Fox", "Alex Morgan", "Tue, Nov 11", "sounds good!! can my roommate come too? she's been wanting to help out lol")], "Of ", "Volunteer orientation")
chat("xa-08", G1, "formal", "WhatsApp", [
    ("Me", "Good evening, Mrs. Chen. This is Alex Morgan, your contractor. The tile for the bathroom has arrived, and we can begin on Monday."),
    ("Them", "yay finally lol"),
    ("Them", "how loud is it gonna be? i work from home 🙃")], "The ")
# --- the other side formal, Alex casual
chat("xb-01", G2, "casual", "Messages", [
    ("Them", "Good evening, Alex. This is Grandma. I wanted to ask whether you have received the package I mailed last week."),
    ("Me", "omg yes!! the cookies were sooo good"),
    ("Them", "I am glad to hear that. Did you also find the scarf I included?")], "Yes ")
chat("xb-02", G2, "casual", "Slack", [
    ("Robert Hale", "Good morning, Alex. Could you please confirm whether the quarterly report will be ready by Friday?"),
    ("Alex Morgan", "yep should be! just waiting on numbers from finance"),
    ("Robert Hale", "Thank you. Do you anticipate any delays with the finance team?")], "Hopefully ", category=None)
chat("xb-03", G2, "casual", "Messages", [
    ("Them", "Hello Alex. I am your new neighbor in 4B. I wanted to introduce myself and ask whether the building has a recycling room."),
    ("Me", "hey welcome!! yeah it's in the basement"),
    ("Them", "Thank you very much. Is it open at all hours, or only during the day?")], "I ")
chat("xb-04", G2, "casual", "Discord", [
    ("Coach Martin", "Good afternoon, team. Practice on Thursday will begin at 6:30 PM. Please confirm your attendance."),
    ("Me", "i'll be there!"),
    ("Coach Martin", "Thank you, Alex. Could you also bring the spare cones from last week?")], "Yep ")
chat("xb-05", G2, "casual", "Messages", [
    ("Them", "Hi Alex, this is Uncle David. I hope you are doing well. Will you be joining us for the holiday dinner on the 24th?"),
    ("Me", "hiii yes def coming!!"),
    ("Them", "Wonderful. Would you like me to pick you up from the train station?")], "That ")
chat("xb-06", G2, "casual", "WhatsApp", [
    ("Them", "Dear Alex, the book club will meet at the library this Thursday. We kindly ask everyone to finish chapters 10 through 14."),
    ("Me", "ugh i'm so behind lol"),
    ("Them", "That is quite all right. Will you still be able to attend?")], "Yeah ")
chat("xb-07", G2, "casual", "Messages", [
    ("Them", "Good morning, Alex. It was lovely meeting you at the gallery opening. Would you be interested in visiting the new exhibit together next weekend?"),
    ("Me", "omg yes that'd be fun"),
    ("Them", "Excellent. Would Saturday afternoon suit you?")], "Saturday ")
chat("xb-08", G2, "casual", "Slack", [
    ("Dr. Evans", "Hello Alex. Thank you for your help with the lab setup yesterday. Could you also label the sample trays before Monday?"),
    ("Alex Morgan", "ya no prob!"),
    ("Dr. Evans", "Much appreciated. Do you need the updated label template?")], "Oh ", category=None)
# --- same register guards
chat("xc-01", "same-casual", "casual", "Messages", [
    ("Them", "dude the concert was insane"), ("Me", "IKR my ears are still ringing lol"), ("Them", "we gotta go again next year")], "100% ")
chat("xc-02", "same-casual", "casual", "Discord", [
    ("Sam", "who's up for pizza after"), ("Me", "meee"), ("Sam", "ok pepperoni or veggie")], "Both ")
mail("xc-03", "same-casual", "casual", [
    ("Riley Chen", "Alex Morgan", "Sat, Nov 15", "heyyy did u still want my old bike? it's just sitting in the garage lol")], "Yes ", "bike!!")
chat("xc-04", "same-casual", "casual", "Messages", [
    ("Them", "running 10 min late sorry!!"), ("Me", "np i'm grabbing coffee anyway"), ("Them", "ur the best. want me to grab u a pastry?")], "Omg ")
mail("xc-05", "same-formal", "formal", [
    ("Laura Kim", "Alex Morgan", "Mon, Nov 10", "Dear Alex,\n\nThank you for the revised contract. Our legal team has one remaining question regarding the termination clause. Could you clarify the notice period?\n\nBest regards,\nLaura Kim")], "Thank ", "Contract: termination clause")
chat("xc-06", "same-formal", "formal", "WhatsApp", [
    ("Them", "Good morning, Mr. Morgan. This is Harbor Hotel. Your reservation for December 3 is confirmed. Do you require airport transportation?"),
    ("Me", "Good morning, and thank you for the confirmation. Yes, I would appreciate transportation."),
    ("Them", "Certainly. Could you please share your flight number and arrival time?")], "My ")
mail("xc-07", "same-formal", "formal", [
    ("Alex Morgan", "Grace Kim", "Thu, Nov 6", "Dear Grace,\n\nPlease find attached the draft agenda for the board meeting. I would appreciate your comments by Friday.\n\nKind regards,\nAlex"),
    ("Grace Kim", "Alex Morgan", "Thu, Nov 6", "Dear Alex,\n\nThank you. The agenda looks good. Could we move the budget item before the hiring update?\n\nBest regards,\nGrace")], "Certainly. ", "Board agenda")
chat("xc-08", "same-formal", "formal", "Slack", [
    ("Maria Lopez", "Alex, the client has asked for a call to review the incident report. Are you available tomorrow afternoon?"),
    ("Alex Morgan", "Certainly. I am available between 2:00 and 4:00 PM."),
    ("Maria Lopez", "Thank you. Should we include the security team as well?")], "I ", category=None)

out = pathlib.Path(__file__).with_name("cases-confirm.jsonl")
out.write_text("".join(json.dumps(c, ensure_ascii=False) + "\n" for c in C))
print(len(C), "cases ->", out)
