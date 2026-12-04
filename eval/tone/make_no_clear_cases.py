#!/usr/bin/env python3
"""Writes eval/tone/cases-no-clear.jsonl (job 82): fresh single-message threads (one incoming email or a first
chat message, nothing from the writer yet), where ThreadTone has to read the tone from one message. Written
before the reader change; synthetic, stand-in names only (the writer is Alex Morgan)."""
import json, pathlib

C = []
def mail(id, group, expect, sender, body, before, subject, category="Work"):
    screen = f"Subject: {subject}\n\nFrom: {sender}\nTo: Alex Morgan\nDate: Tue, Dec 2\n\n{body}"
    C.append(dict(id=id, group=group, expect=expect, category=category, app="Google Chrome", surface="email",
                  domain="mail.google.com", screen=screen, before=before))
def chat(id, group, expect, app, who, text, before, category="Chats"):
    C.append(dict(id=id, group=group, expect=expect, category=category, app=app, surface="chat", domain=None,
                  screen=f"{who}: {text}", before=before))

G1, G2 = "single-casual", "single-formal"
# --- casual
mail("nc-01", G1, "casual", "Aunt Ruth", "Hi honey!\n\nJust wanted to say we loved seeing you at Thanksgiving. Uncle Pete is still talking about your pie. Come back soon okay?\n\nLove you lots,\nRuth xx", "Thank ", "Thanksgiving", "Personal")
mail("nc-02", G1, "casual", "Sam Ortiz", "hey! found a bunch of old photos from the camping trip, want me to send them over? some of them are hilarious", "Yes ", "photos", "Personal")
mail("nc-03", G1, "casual", "Priya Shah", "Hi Alex,\n\nHope you're good! Are you still up for coffee next week? I'm free Tuesday or Thursday afternoon, whatever's easier for you.\n\nPriya", "Thursday ", "coffee?", "Personal")
mail("nc-04", G1, "casual", "Dad", "Hey kiddo, the car's ready whenever you want to pick it up. Mechanic says it was just the battery. Call me when you're on your way\n\nDad", "Thanks ", "car", "Personal")
mail("nc-05", G1, "casual", "Leo Park", "Hiya! Quick one, do you still have my cooler from the beach day? No rush, just need it for the weekend :)", "I ", "cooler", "Personal")
chat("nc-06", G1, "casual", "Messages", "Them", "hey stranger! you around this weekend? we're doing a little thing at our place saturday", "I ")
chat("nc-07", G1, "casual", "WhatsApp", "Mia", "Morning sunshine! Did you make it home ok last night? x", "Yes ")
chat("nc-08", G1, "casual", "Messages", "Them", "Can you grab milk on the way home? We're out. Love you", "Sure ")
mail("nc-09", G1, "casual", "Chris Bell", "Hey Alex!\n\nGuess who finally booked the Lisbon trip?? Still keen to join for a few days? Would be so fun.\n\nCheers,\nChris", "I'm ", "Lisbon!!", "Personal")
chat("nc-10", G1, "casual", "Discord", "Nate", "you still got that spare controller? mine just died mid game", "Yeah ")
# --- formal
mail("nf-01", G2, "formal", "Helen Brooks", "Hi Alex,\n\nThank you for meeting with our team yesterday. As discussed, I have attached the revised proposal for your review. Please send any comments by Friday so we can finalize the contract.\n\nThank you,\nHelen Brooks\nAccount Manager, Crestview Partners", "Thank ", "Revised proposal")
mail("nf-02", G2, "formal", "Victor Hale", "Hello Alex,\n\nI am following up on the invoice sent on November 14. Our records show that it remains unpaid. Could you confirm the expected payment date?\n\nBest,\nVictor Hale\nAccounts Receivable", "The ", "Invoice 2291")
mail("nf-03", G2, "formal", "Office of the Registrar", "Dear Student,\n\nYour registration for the spring term is incomplete. Please submit the required documents through the student portal by December 15.\n\nRegistrar's Office", "I ", "Spring registration", "Personal")
mail("nf-04", G2, "formal", "Monica Reyes", "Alex,\n\nPlease review the attached quarterly figures before Thursday's board meeting. The finance committee has requested a summary of the variances in the operating budget.\n\nRegards,\nMonica Reyes\nChief Financial Officer", "I ", "Q3 figures")
mail("nf-05", G2, "formal", "Thomas Grey", "Good afternoon Alex,\n\nOur firm has been retained to review the lease agreement for the Elm Street property. We would appreciate a copy of the signed amendment at your convenience.\n\nKind regards,\nThomas Grey\nGrey & Associates", "Please ", "Elm Street lease")
chat("nf-06", G2, "formal", "Messages", "Them", "Hello, this is Northside Dental. This is a reminder of your appointment on Thursday, December 4, at 2:30 PM. Please reply to confirm.", "Confirmed")
mail("nf-07", G2, "formal", "Laura Kim", "Hi Alex,\n\nThe hiring committee has completed its review of your application. We would like to schedule a second interview with the department head. Please indicate your availability for the week of December 8.\n\nBest regards,\nLaura Kim\nHuman Resources", "Thank ", "Second interview")
chat("nf-08", G2, "formal", "Slack", "Dr. Patel", "Good morning. Please send me the final version of the grant report before noon so that I can submit it to the foundation.", "I ", "Work")
mail("nf-09", G2, "formal", "Customer Support", "Hello,\n\nWe received your request regarding order 48213. To process the return, please provide the original receipt and a photo of the damaged item.\n\nSincerely,\nCustomer Support Team", "I ", "Order 48213", "Personal")
mail("nf-10", G2, "formal", "Robert Lane", "Alex,\n\nThe contractor has submitted the revised schedule. The foundation work will begin on January 6 and is expected to take three weeks. Please confirm whether this timeline is acceptable.\n\nThanks,\nRobert Lane\nProject Manager", "The ", "Revised schedule")

p = pathlib.Path(__file__).with_name("cases-no-clear.jsonl")
p.write_text("\n".join(json.dumps(c, ensure_ascii=False) for c in C) + "\n")
print(p, len(C))
