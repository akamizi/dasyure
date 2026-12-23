--  Consent to a quote (FEP-044f): who may quote a post, when a stamp is
--  one, and what an answer changes.
package Dasyure_Quote_Helpers
  with SPARK_Mode
is
   pragma Pure;

   --  Whom an account lets quote its public and unlisted posts.
   type Quote_Policy is (Everyone, Followers_Only, Nobody);

   --  The names in user.json; any other name is Everyone.
   function Name_Of (Policy : Quote_Policy) return String is
     (case Policy is
         when Everyone       => "everyone",
         when Followers_Only => "followers",
         when Nobody         => "nobody")
   with Global => null;

   function Policy_Of (Name : String) return Quote_Policy
   with
     Global => null,
     Post =>
       Policy_Of'Result =
         (if Name = "followers" then Followers_Only
          elsif Name = "nobody" then Nobody
          else Everyone);

   --  Open: the post is public or unlisted.  Refused: this very quote was
   --  refused or taken back before.
   function May_Quote
     (Policy      : Quote_Policy;
      Open        : Boolean;
      Same_Author : Boolean;
      Follower    : Boolean;
      Refused     : Boolean) return Boolean
   with
     Global => null,
     Post =>
       May_Quote'Result =
         (Same_Author
          or else (Open
                   and then not Refused
                   and then (Policy = Everyone
                             or else (Policy = Followers_Only
                                      and then Follower))));

   function Valid_Stamp
     (Is_Authorization : Boolean;
      Same_Host        : Boolean;
      Quote_Matches    : Boolean;
      Target_Matches   : Boolean;
      Author_Matches   : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Valid_Stamp'Result =
         (Is_Authorization and then Same_Host and then Quote_Matches
          and then Target_Matches and then Author_Matches);

   type Quote_State is (Pending, Accepted, Rejected, Revoked);

   --  The state in Mastodon's API, and in the record.
   function Shown_Name (State : Quote_State) return String is
     (case State is
         when Pending  => "pending",
         when Accepted => "accepted",
         when Rejected => "rejected",
         when Revoked  => "revoked")
   with Global => null;

   type Quote_Answer is (Granted, Denied, Withdrawn);

   --  Only a quote that waits can be granted: a refusal and a withdrawal
   --  stand, whatever arrives late or twice.
   function After
     (State : Quote_State; Answer : Quote_Answer) return Quote_State
   with
     Global => null,
     Post =>
       After'Result =
         (if State in Rejected | Revoked then State
          elsif Answer = Granted then Accepted
          elsif Answer = Denied then Rejected
          else Revoked);
end Dasyure_Quote_Helpers;
