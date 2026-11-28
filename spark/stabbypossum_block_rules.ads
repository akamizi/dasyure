--  The decisions about a block (doc/block-rules.md), proved.  The code
--  around them reads and writes the rows and logs; it decides nothing.
package Stabbypossum_Block_Rules
  with SPARK_Mode
is
   pragma Pure;

   --  Invariant 6: what a Block that came in is, checked character by
   --  character before anything is written.
   type Block_Form is
     (Form_Accepted,
      Form_Not_A_Block,       --  type is not exactly "Block"
      Form_Actor_Not_Signer,  --  actor is not the owner of the signing key
      Form_Object_Not_Local,  --  object is no local user nor an alias
      Form_Id_Off_Host);      --  id is not on the actor's host

   function Check_Block_Form
     (Type_Name       : String;
      Actor           : String;
      Key_Owner       : String;
      Object_Is_Local : Boolean;
      Id_Host         : String;
      Actor_Host      : String) return Block_Form
   with
     Global => null,
     Post =>
       Check_Block_Form'Result =
         (if Type_Name /= "Block" then Form_Not_A_Block
          elsif Actor = "" or else Actor /= Key_Owner
          then Form_Actor_Not_Signer
          elsif not Object_Is_Local then Form_Object_Not_Local
          elsif Actor_Host = "" or else Id_Host /= Actor_Host
          then Form_Id_Off_Host
          else Form_Accepted)
       and then
         (Check_Block_Form'Result = Form_Accepted) =
           (Type_Name = "Block"
            and then Actor /= "" and then Actor = Key_Owner
            and then Object_Is_Local
            and then Actor_Host /= "" and then Id_Host = Actor_Host);

   --  Invariant 3: what recording it came to.  Every outcome is said.
   type Record_Outcome is
     (Recorded,          --  the None row is written
      Already_Blocked,   --  a None row was there already
      Refused_Form,      --  the form check refused it
      Refused_Target,    --  a target that is no ban from the community
      Left_Community,    --  a community's ban: the community is left
      Failed);           --  a row or a file could not be written

   --  What is done with a Block that came in, in this order: its form
   --  first, before anything is written; a community's ban leaves the
   --  community; any other Block naming a target is refused (a ban told
   --  by a moderator elsewhere is left to the community's own Announce);
   --  one already standing is kept as it is; else recorded.
   type Block_Step is (Refuse, Leave_Community, Keep, Record_Block);

   function Next_Step
     (Form       : Block_Form;
      Has_Target : Boolean;
      Is_Ban     : Boolean;
      Already    : Boolean) return Block_Step
   with
     Global => null,
     Post =>
       Next_Step'Result =
         (if Form /= Form_Accepted then Refuse
          elsif Is_Ban then Leave_Community
          elsif Has_Target then Refuse
          elsif Already then Keep
          else Record_Block)
       and then (if Form /= Form_Accepted then Next_Step'Result = Refuse)
       and then (if Next_Step'Result = Leave_Community then Is_Ban)
       and then (Next_Step'Result = Record_Block)
                  = (Form = Form_Accepted and then not Has_Target
                     and then not Is_Ban and then not Already);

   --  A ban from a community: a Block naming as its target a community
   --  the user follows, or a Group known here, sent by that community
   --  itself.  Nobody else -- a moderator included, whose ban reaches us
   --  as the community's Announce -- can make the user leave it: a
   --  signed account on the same host is anybody who signed up there.
   function Is_Community_Ban
     (Has_Target      : Boolean;
      Known_Community : Boolean;
      Actor           : String;
      Community       : String) return Boolean
   with
     Global => null,
     Post =>
       Is_Community_Ban'Result =
         (Has_Target and then Known_Community
          and then Actor /= "" and then Actor = Community);

   --  A ban the community itself announces: the Announce is signed by
   --  the community, and the Block's target is that community.
   function Is_Announced_Ban
     (Is_Block_Inside : Boolean;
      Signer          : String;
      Announcer       : String;
      Target          : String) return Boolean
   with
     Global => null,
     Post =>
       Is_Announced_Ban'Result =
         (Is_Block_Inside and then Signer /= ""
          and then Signer = Announcer and then Target = Announcer);

   --  A refused Block is told to the user as an attempt only when it is
   --  a forgery: signed (so its signer can be named) by someone else than
   --  the actor it claims, or with an id on another host.  A well-formed
   --  Block refused for its target -- a moderator's copy of a ban, a
   --  site ban -- is somebody's real act, and is never called forged.
   function Notify_Attempt
     (Step   : Block_Step;
      Form   : Block_Form;
      Signed : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Notify_Attempt'Result =
         (Step = Refuse and then Signed
          and then Form in Form_Actor_Not_Signer | Form_Id_Off_Host)
       and then (if Form = Form_Accepted then not Notify_Attempt'Result);

   --  Invariant 1: a row with Purge on the author holds for this reader
   --  when it is the instance's or the administrator's, which hold for
   --  everybody, or the reader's own.  No reader (the shared inbox, the
   --  federated timeline, the stored objects) has only the first two.
   function Purge_Holds
     (Instance_Row : Boolean;
      Admin_Row    : Boolean;
      Own_Row      : Boolean;
      Has_Reader   : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Purge_Holds'Result =
         (Instance_Row or else Admin_Row
          or else (Has_Reader and then Own_Row))
       and then (if not Has_Reader
                 then Purge_Holds'Result = (Instance_Row or else Admin_Row));

   --  The federated timeline as each user sees it: an entry is marked
   --  for the reader when its author or the account boosting it is on
   --  None for the reader; it is never left out.
   function Marked_For_Reader
     (Author_Blocked  : Boolean;
      Booster_Blocked : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Marked_For_Reader'Result = (Author_Blocked or else Booster_Blocked);

   --  Invariant 4: whether a row written now replaces the one standing
   --  for the same target.  A row of the code only ever makes a
   --  person's row harsher; a resurrected row is gone and anything
   --  replaces it.
   function Replaces
     (Old_Present     : Boolean;
      Old_Resurrected : Boolean;
      Old_Is_Block    : Boolean;
      New_Is_Block    : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Replaces'Result =
         (not Old_Present
          or else Old_Resurrected
          or else (New_Is_Block and then not Old_Is_Block))
       and then
         (if Old_Present and then not Old_Resurrected and then Old_Is_Block
          then not Replaces'Result)
       and then
         (if Old_Present and then not Old_Resurrected and then not New_Is_Block
          then not Replaces'Result);
end Stabbypossum_Block_Rules;
