#!/usr/bin/env python3
"""Writes eval/tone/cases.jsonl: threads with a clear tone for the tone-matching gate (crunch job 77).
Synthetic, stand-in names only (the writer is Alex Morgan). `expect` is the register the reply should
have (for the judges' reference and the report), `group` the case's kind:
  chat-casual / chat-formal      Chats app (today: the casual Chats preset)
  mail-casual / mail-formal      Gmail (today: the formal Work preset)
  theirs-casual-mine-formal      the other person is casual, Alex's own earlier messages are formal -> formal
  theirs-formal-mine-casual      the other person is formal, Alex's own earlier messages are casual -> casual
  slack-casual / slack-formal    Slack (no category today: no tone note)
"""
import json, pathlib

C = []
def chat(id, group, expect, app, lines, before, category="Chats", surface="chat"):
    screen = "\n".join(f"{who}: {text}" for who, text in lines)
    C.append(dict(id=id, group=group, expect=expect, category=category, app=app, surface=surface,
                  domain=None, screen=screen, before=before))
def mail(id, group, expect, msgs, before, subject, category="Work", app="Google Chrome", domain="mail.google.com"):
    parts = []
    for sender, to, date, body in msgs:
        parts.append(f"From: {sender}\nTo: {to}\nDate: {date}\n\n{body}")
    screen = f"Subject: {subject}\n\n" + "\n\n".join(parts)
    C.append(dict(id=id, group=group, expect=expect, category=category, app=app, surface="email",
                  domain=domain, screen=screen, before=before))

# --- chat-casual (control): friends texting, Messages = Chats
chat("cc-01", "chat-casual", "casual", "Messages", [
    ("Them", "yo are we still on for tacos tonight"),
    ("Me", "yesss obviously"),
    ("Them", "ok sick, 7 at the usual spot?? or is that too early lol")], "7 ")
chat("cc-02", "chat-casual", "casual", "Messages", [
    ("Them", "did u see the finale"),
    ("Me", "NO dont spoil it i'm like 2 eps behind"),
    ("Them", "omg ok ok my lips are sealed. tell me when u finish tho")], "I ")
chat("cc-03", "chat-casual", "casual", "Discord", [
    ("Riley", "anyone down for a couple games later"),
    ("Me", "maybe after dinner"),
    ("Riley", "bet. 9ish? jordan said hes in too")], "9 ")
chat("cc-04", "chat-casual", "casual", "Messages", [
    ("Them", "mom says ur bringing dessert sunday??"),
    ("Me", "lol news to me"),
    ("Them", "well now u are 😂 she's expecting pie")], "I ")
chat("cc-05", "chat-casual", "casual", "Messages", [
    ("Them", "how was the interview!!"),
    ("Me", "honestly kinda good??"),
    ("Them", "ahhh tell me everything")], "So ")

# --- chat-formal: formal thread in a Chats app (today's Chats preset says lowercase casual)
chat("cf-01", "chat-formal", "formal", "Messages", [
    ("Them", "Hello Mr. Morgan, this is Dana from Westlake Property Management. The plumber is scheduled for Thursday between 10 AM and 2 PM. Will someone be home to let him in?"),
    ("Me", "Hello Dana, thank you for arranging this. I will check my schedule and confirm shortly."),
    ("Them", "Thank you. Please also let me know if there is a pet in the unit.")], "Yes ")
chat("cf-02", "chat-formal", "formal", "Messages", [
    ("Them", "Good afternoon. This is Dr. Patel's office confirming your appointment on Monday, November 17 at 9:30 AM. Please reply to confirm or call us to reschedule."),
    ("Me", "Good afternoon. I would like to confirm the appointment, but I may need to arrive a few minutes late."),
    ("Them", "Thank you for letting us know. How late do you expect to be?")], "About ")
chat("cf-03", "chat-formal", "formal", "WhatsApp", [
    ("Them", "Dear Alex, thank you for your interest in our catering services. For an event of 40 guests, our standard package starts at $45 per person. Would you like us to prepare a detailed quote?"),
    ("Me", "Dear Ms. Alvarez, thank you for the quick response. A detailed quote would be very helpful."),
    ("Them", "Certainly. Could you please confirm the date, the venue and any dietary requirements?")], "The ", category="Chats")
chat("cf-04", "chat-formal", "formal", "Messages", [
    ("Them", "Hi Alex, this is Tom Becker, your contractor. The countertop samples have arrived. When would be a convenient time for you to review them?"),
    ("Me", "Hello Tom, thank you for the update. I am available most afternoons this week."),
    ("Them", "Would Wednesday at 3 PM work for you? I can bring them to your home.")], "Wednesday ")
chat("cf-05", "chat-formal", "formal", "WhatsApp", [
    ("Them", "Good morning Alex. I am Professor Kim's assistant. The professor has asked whether you could present your findings at the department seminar on December 4."),
    ("Me", "Good morning, and thank you for the invitation. I would be honored to present."),
    ("Them", "Wonderful. How much time would you need for the presentation, and will you require a projector?")], "I ")
chat("cf-06", "chat-formal", "formal", "Messages", [
    ("Them", "Hello, this is Sarah from Lakeview Bank. We noticed you started a mortgage application but did not complete it. Is there anything we can help you with?"),
    ("Me", "Hello Sarah, thank you for following up. I had a question about the required documents."),
    ("Them", "Of course. Which documents would you like me to explain?")], "I ")
chat("cf-07", "chat-formal", "formal", "Discord", [
    ("Moderator", "Hello Alex, thank you for applying to join the volunteer moderation team. Could you briefly describe your previous moderation experience?"),
    ("Me", "Hello, thank you for considering my application. I moderated a writing community of about 2,000 members for two years."),
    ("Moderator", "That is helpful, thank you. How would you handle a member who repeatedly ignores warnings?")], "I ")

# --- mail-casual: casual email in Gmail (Work preset today)
mail("mc-01", "mail-casual", "casual", [
    ("Riley Chen", "Alex Morgan", "Sat, Nov 8", "heyyy so cabin weekend is officially happening!! 🎉 can u bring the board games + maybe snacks? also lmk if ur driving or need a ride"),
], "Yes ", "cabin!!!")
mail("mc-02", "mail-casual", "casual", [
    ("Jordan Lee", "Alex Morgan", "Tue, Oct 21", "dude. found our old band photos from college. attaching the worst one. we need to recreate this at the reunion lol"),
], "That ", "lmaooo")
mail("mc-03", "mail-casual", "casual", [
    ("Mom", "Alex Morgan", "Sun, Nov 2", "Hi sweetie! Dad and I were thinking of visiting the weekend of the 22nd. No pressure at all if it's busy, just let us know! Love you xx"),
], "The ", "visit?")
mail("mc-04", "mail-casual", "casual", [
    ("Sam Patel", "Alex Morgan", "Fri, Nov 14", "ok so I owe you like a million coffees for helping me move. when are you free?? my treat, no arguing"),
], "You ", "coffee on me")
mail("mc-05", "mail-casual", "casual", [
    ("Emma Wilson", "Alex Morgan, Riley Chen", "Wed, Oct 29", "guys!!! halloween party at mine friday, costumes mandatory (yes alex that means you this year 👀). bring a drink or a snack!"),
    ("Riley Chen", "Emma Wilson, Alex Morgan", "Wed, Oct 29", "I'm SO in. going as a lobster"),
], "I ", "Re: halloween!!!")
mail("mc-06", "mail-casual", "casual", [
    ("Jordan Lee", "Alex Morgan", "Mon, Nov 10", "hey did you ever finish that book I lent you? no rush, my sister wants to borrow it after"),
], "I ", "the book")

# --- mail-formal (control)
mail("mf-01", "mail-formal", "formal", [
    ("Laura Kim", "Alex Morgan", "Mon, Nov 3", "Dear Alex,\n\nThank you for your proposal. Our legal team has reviewed the statement of work and has two comments regarding the payment schedule in section 4. Could we schedule a call this week to discuss them?\n\nBest regards,\nLaura Kim\nProcurement Manager"),
], "Thank ", "Statement of work: comments")
mail("mf-02", "mail-formal", "formal", [
    ("Grace Kim", "Alex Morgan", "Wed, Oct 22", "Hi Alex,\n\nThe board meeting has been moved to November 12. Please send your slides by November 7 so we can compile the deck.\n\nThank you,\nGrace"),
], "Thanks ", "Board meeting date")
mail("mf-03", "mail-formal", "formal", [
    ("Westlake Property Management", "Alex Morgan", "Thu, Oct 30", "Dear Resident,\n\nOur records show that your lease ends on December 31. Please let us know by November 15 whether you intend to renew.\n\nSincerely,\nWestlake Property Management"),
], "I ", "Lease renewal")
mail("mf-04", "mail-formal", "formal", [
    ("Daniel Reyes", "Alex Morgan", "Tue, Nov 11", "Hello Alex,\n\nFollowing up on our call. We can hold the current per-seat price for Q1 if you sign the 2-year term by December 15. Otherwise the new rate applies from January.\n\nBest,\nDaniel"),
], "Thanks ", "Contract renewal: Q1 pricing")
mail("mf-05", "mail-formal", "formal", [
    ("Talent Team, Northwind", "Alex Morgan", "Fri, Nov 7", "Dear Alex,\n\nThank you for interviewing with us. We would like to invite you to a final round with our VP of Product. Please share your availability for next week.\n\nKind regards,\nThe Northwind Talent Team"),
], "Thank ", "Final interview")

# --- theirs casual, mine formal: keep it formal
mail("tm-01", "theirs-casual-mine-formal", "formal", [
    ("Alex Morgan", "Chris Novak", "Mon, Nov 3", "Dear Chris,\n\nThank you for meeting with us last week. As discussed, I have attached the revised proposal, including the updated timeline and pricing.\n\nKind regards,\nAlex Morgan"),
    ("Chris Novak", "Alex Morgan", "Wed, Nov 5", "hey!! looks great 🙌 quick q tho, can we push the kickoff a week? team's slammed rn"),
], "Thank ", "Revised proposal")
mail("tm-02", "theirs-casual-mine-formal", "formal", [
    ("Alex Morgan", "Jess Park", "Thu, Oct 30", "Dear Ms. Park,\n\nThank you for your order. Your invoice is attached; payment is due within 30 days. Please let me know if you have any questions.\n\nBest regards,\nAlex Morgan\nAccounts, Brightline Studio"),
    ("Jess Park", "Alex Morgan", "Fri, Oct 31", "omg thank u!! lol is there any way to split it into 2 payments? budget's kinda tight this month"),
], "Thank ", "Invoice #2041")
mail("tm-03", "theirs-casual-mine-formal", "formal", [
    ("Alex Morgan", "Max Turner", "Tue, Nov 4", "Hello Max,\n\nWelcome to the Acme onboarding program. Your first session is scheduled for Monday at 10:00 AM. Please complete the attached forms beforehand.\n\nBest regards,\nAlex Morgan\nHR Coordinator"),
    ("Max Turner", "Alex Morgan", "Tue, Nov 4", "yo thanks!! super pumped. do i need to bring my laptop or u guys give one?"),
], "You ", "Welcome to Acme")
chat("tm-04", "theirs-casual-mine-formal", "formal", "Messages", [
    ("Me", "Hello Ms. Lopez, this is Alex Morgan from Lakeside Dental. I am writing to confirm your cleaning appointment on Friday at 2:00 PM."),
    ("Them", "omg thank u for the reminder!! totally forgot lol"),
    ("Them", "can i bring my kid? shes 6 and also needs a checkup")], "Yes ")
mail("tm-05", "theirs-casual-mine-formal", "formal", [
    ("Alex Morgan", "Tyler Brooks", "Mon, Nov 10", "Dear Tyler,\n\nThank you for submitting your manuscript. Our editorial team will review it and respond within six weeks.\n\nSincerely,\nAlex Morgan\nAssociate Editor"),
    ("Tyler Brooks", "Alex Morgan", "Mon, Nov 10", "awesome thx!! 🙏 any chance it could be faster? got another offer pending lol"),
], "Thank ", "Manuscript submission")
chat("tm-06", "theirs-casual-mine-formal", "formal", "WhatsApp", [
    ("Me", "Good evening, Mr. Hart. This is Alex Morgan from Pinecrest Realty. The sellers have accepted your offer of $412,000. Congratulations."),
    ("Them", "WAIT REALLY?? 🎉🎉 dude thats insane"),
    ("Them", "ok what do we do now lol")], "The ")

# --- theirs formal, mine casual: stay casual
chat("tf-01", "theirs-formal-mine-casual", "casual", "Messages", [
    ("Them", "Good morning, Alex. I hope you are well. I wanted to ask whether you will be attending the family dinner on Saturday evening."),
    ("Me", "hiii aunt ruth yes def coming!!"),
    ("Them", "Wonderful. Would you be able to bring a side dish? Perhaps a salad.")], "Yes ")
chat("tf-02", "theirs-formal-mine-casual", "casual", "Messages", [
    ("Them", "Hello Alex. This is Grandpa. I have learned how to send messages. Please let me know if you received this one."),
    ("Me", "GRANDPA!! yes got it 😂 look at u go"),
    ("Them", "Thank you. Are you coming to visit at Thanksgiving?")], "Yes ")
chat("tf-03", "theirs-formal-mine-casual", "casual", "Discord", [
    ("Priya", "Good evening everyone. I would like to propose that we begin the campaign session at 8:00 PM instead of 7:30 PM this week."),
    ("Me", "works 4 me lol"),
    ("Priya", "Thank you, Alex. Could you also confirm whether you have finished updating your character sheet?")], "Yes ")
chat("tf-04", "theirs-formal-mine-casual", "casual", "Messages", [
    ("Them", "Hi Alex. It was a pleasure meeting you at the climbing gym yesterday. Would you be interested in climbing together again next week?"),
    ("Me", "omg yes that was so fun"),
    ("Them", "Great. Which evenings are you usually available?")], "I ")
chat("tf-05", "theirs-formal-mine-casual", "casual", "WhatsApp", [
    ("Them", "Dear Alex, the neighborhood association will hold its meeting on Tuesday. We would appreciate it if you could bring the folding chairs."),
    ("Me", "ya np i got u"),
    ("Them", "Thank you very much. Could you also arrive fifteen minutes early to help set up?")], "Yes ")

# --- Slack (no category today)
chat("sl-01", "slack-casual", "casual", "Slack", [
    ("Jordan Lee", "lol the build broke again 🙃"),
    ("Alex Morgan", "classic. was it the flaky test again"),
    ("Jordan Lee", "yep. wanna pair on fixing it for real after lunch?")], "Yes ", category=None)
chat("sl-02", "slack-casual", "casual", "Slack", [
    ("Sam Patel", "who's getting boba"),
    ("Alex Morgan", "me me me"),
    ("Sam Patel", "ok taking orders, what do u want")], "I ", category=None)
chat("sl-03", "slack-formal", "formal", "Slack", [
    ("Maria Lopez", "Alex, the customer has requested a written summary of yesterday's outage for their leadership. Could you draft it by end of day?"),
    ("Alex Morgan", "Certainly. I will include the timeline, the root cause and the steps we are taking to prevent a recurrence."),
    ("Maria Lopez", "Thank you. Please also include an estimate for when the permanent fix will ship.")], "I ", category=None)
chat("sl-04", "slack-formal", "formal", "Slack", [
    ("Chen Wu", "Hello Alex. The security review of the integration is complete. We found one low-severity issue that should be fixed before launch."),
    ("Alex Morgan", "Thank you, Chen. Could you share the details of the issue?"),
    ("Chen Wu", "Certainly. The revocation dialog does not state which customer data the app had access to. Who on your team should own the fix?")], "I ", category=None)

# --- no thread on screen: the place's tone applies (Work, AI) or none (Chats)
def solo(id, expect, category, app, surface, screen, before, domain=None):
    C.append(dict(id=id, group="no-thread", expect=expect, category=category, app=app, surface=surface,
                  domain=domain, screen=screen, before=before))
solo("nt-01", "formal", "Work", "Google Chrome", "email", "To: Grace Kim\nSubject: Q3 roadmap draft", "Hi Grace, ", "mail.google.com")
solo("nt-02", "formal", "Work", "Google Chrome", "email", "To: Westlake Property Management\nSubject: Parking permit", "Hello, ", "mail.google.com")
solo("nt-03", "formal", "Work", "Google Chrome", "email", "To: Talent Team, Northwind\nSubject: Application follow-up", "Dear Talent Team, ", "mail.google.com")
solo("nt-04", "formal", "Work", "Google Chrome", "document", "Onboarding plan for new support hires\nGoals", "In the first two weeks, ", "docs.google.com")
solo("nt-05", "formal", "Work", "Google Chrome", "document", "Incident summary: export outage, October 14\nWhat happened", "On October 14, ", "docs.google.com")
solo("nt-06", "plain", "AI", "Claude", "agentPrompt", "", "Write a short welcome email for new customers who ")
solo("nt-07", "plain", "AI", "Claude", "agentPrompt", "", "I have a CSV of orders with columns date, region and total. ")
solo("nt-08", "plain", "AI", "Claude", "agentPrompt", "", "Can you review this paragraph and ")
solo("nt-09", "casual", "Chats", "Messages", "chat", "", "hey are you ")
solo("nt-10", "casual", "Chats", "Messages", "chat", "", "Happy birthday! ")

out = pathlib.Path(__file__).with_name("cases.jsonl")
out.write_text("".join(json.dumps(c, ensure_ascii=False) + "\n" for c in C))
print(len(C), "cases ->", out)
