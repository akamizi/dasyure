with Ada.Calendar;
with Ada.Containers.Indefinite_Vectors;
with Ada.Exceptions;
with Ada.Strings.Unbounded; use Ada.Strings.Unbounded;

with Dasyure_Actor;
with Dasyure_Delete_Evidence;
with Dasyure_Inbound_Signature_Helpers;
with Dasyure_Log;
with Dasyure_Queue;
with Dasyure_Quote_Helpers; use Dasyure_Quote_Helpers;
with Dasyure_Quotes;
with Dasyure_S2S_HTTP;

package body Dasyure_Quote_Consent is
   use Dasyure_JSON;
   use type Ada.Calendar.Time;
   use type Dasyure_JSON.Value_Kind;

   Here   : constant String := "src/activitypub/dasyure_quote_consent.adb";
   Public : constant String := "https://www.w3.org/ns/activitystreams#Public";
   Asking : constant String := "/QuoteRequest";

   Hour : constant := 3_600;
   Day  : constant := 24 * Hour;

   --  A stamp not read yet is asked for again every hour, for three days;
   --  one that was read, once a week.
   Again_After : constant := Hour;
   Give_Up     : constant := 3 * Day;
   Reread      : constant := 7 * Day;

   --  Few at a time: each may be a request to another server.
   At_Once : constant := 5;
   Every   : constant Duration := 5.0;

   --  Of the maintenance loop alone.
   Last_Run    : Ada.Calendar.Time := Ada.Calendar.Time_Of (2000, 1, 1);
   Last_Reread : Long_Long_Integer := 0;

   package ID_Vectors is new
     Ada.Containers.Indefinite_Vectors (Positive, String);

   function Same_Origin (Left, Right : String) return Boolean
     renames Dasyure_Inbound_Signature_Helpers.Same_Origin;

   --  An id, or the id of an object.
   function ID_Of (Item : Value) return String is
     (if Kind (Item) = String_Value then Get (Item)
      elsif Kind (Item) = Object_Value then String_Field (Item, "id")
      else "");

   function Author_Of (Object : Value) return String is
     (if Kind (Object) = Object_Value
      then ID_Of (Field (Object, "attributedTo")) else "");

   function Alone (Actor : String) return Value is
      Result : Value := Create_Array;
   begin
      Append (Result, Create (Actor));
      return Result;
   end Alone;

   function Activity (Kind_Name, ID, Actor, To : String) return Value is
      Result : Value := Create_Object;
   begin
      Set_Field (Result, "@context", Dasyure_Quotes.Context);
      Set_Field (Result, "type", Kind_Name);
      Set_Field (Result, "id", ID);
      Set_Field (Result, "actor", Actor);
      Set_Field (Result, "to", Alone (To));
      return Result;
   end Activity;

   function Msg_Request
     (Note : Value; Target, Target_Author : String) return Value
   is
      Quote  : Value := Read (Write (Note));
      Result : Value := Activity
        ("QuoteRequest", String_Field (Note, "id") & Asking,
         Author_Of (Note), Target_Author);
   begin
      Unset_Field (Quote, "@context");
      Set_Field (Result, "object", Target);
      Set_Field (Result, "instrument", Quote);
      return Result;
   end Msg_Request;

   function Msg_Answer
     (Request  : Value;
      Quote_ID : String;
      Owner    : String;
      Stamp    : String) return Value
   is
      Asker  : constant String := String_Field (Request, "actor");
      About  : Value := Create_Object;
      Result : Value := Activity
        ((if Stamp = "" then "Reject" else "Accept"),
         Dasyure_Quotes.Stamp_ID (Owner, Quote_ID)
         & (if Stamp = "" then "/Reject" else "/Accept"),
         Owner, Asker);
   begin
      Set_Field (About, "type", String'("QuoteRequest"));
      Set_Field (About, "id", String_Field (Request, "id"));
      Set_Field (About, "actor", Asker);
      Set_Field (About, "object", ID_Of (Field (Request, "object")));
      Set_Field (About, "instrument", Quote_ID);
      Set_Field (Result, "object", About);
      if Stamp /= "" then
         Set_Field (Result, "result", Stamp);
      end if;
      return Result;
   end Msg_Answer;

   function Msg_Withdrawal
     (Stamp, Owner, Quote_Author : String) return Value
   is
      --  With its type, a server that knows stamps looks for no post.
      What   : Value := Create_Object;
      Result : Value :=
        Activity ("Delete", Stamp & "#delete", Owner, Quote_Author);
   begin
      Set_Field (What, "type", String'("QuoteAuthorization"));
      Set_Field (What, "id", Stamp);
      Set_Field (Result, "cc", Owner & "/followers");
      Set_Field (Result, "object", What);
      return Result;
   end Msg_Withdrawal;

   function With_Stamp (Note : Value; Stamp : String) return Value is
      Result : Value := Read (Write (Note));
   begin
      if Stamp = "" then
         Unset_Field (Result, "quoteAuthorization");
      else
         Set_Field (Result, "quoteAuthorization", Stamp);
      end if;
      return Result;
   end With_Stamp;

   function Asked_Quote (Request : Value) return String is
      Quote : constant String :=
        (if Kind (Request) = Object_Value
         then ID_Of (Field (Request, "instrument")) else "");
      ID    : constant String := ID_Of (Request);
   begin
      if Quote /= "" then
         return Quote;
      elsif ID'Length > Asking'Length
        and then ID (ID'Last - Asking'Length + 1 .. ID'Last) = Asking
      then
         return ID (ID'First .. ID'Last - Asking'Length);
      else
         return "";
      end if;
   end Asked_Quote;

   function Is_Quote_By
     (Document : Value; Actor, Target : String) return Boolean is
     (Kind (Document) = Object_Value
      and then Actor /= ""
      and then Target /= ""
      and then String_Field (Document, "type")
        in "Note" | "Article" | "Page" | "Question"
      and then Author_Of (Document) = Actor
      and then Same_Origin (String_Field (Document, "id"), Actor)
      and then Dasyure_Quotes.Quoted_ID (Document) = Target);

   function Is_Open (Post : Value) return Boolean is
      function Names_Public (Name : String) return Boolean is
         List : constant Value := Field (Post, Name);
      begin
         if Kind (List) = String_Value then
            return Get (List) = Public;
         elsif Kind (List) = Array_Value then
            for Index in 1 .. Length (List) loop
               if Kind (Get (List, Index)) = String_Value
                 and then String'(Get (Get (List, Index))) = Public
               then
                  return True;
               end if;
            end loop;
         end if;
         return False;
      end Names_Public;
   begin
      return Names_Public ("to") or else Names_Public ("cc");
   end Is_Open;

   function Open_Actor
     (Config : Server; Actor : String; User : out Dasyure_Storage.User)
     return Boolean
   is
      Base : constant String := To_String (Config.Baseurl) & "/";
   begin
      return Dasyure_Quotes.Is_Local (Config, Actor)
        and then Dasyure_Storage.Open_User
          (Config, Actor (Actor'First + Base'Length .. Actor'Last), User)
        and then To_String (User.Actor) = Actor;
   end Open_Actor;

   --  To another account of this server too: through our own inbox, as a
   --  post that mentions it goes.
   function Send
     (Config  : Server;
      User    : Dasyure_Storage.User;
      To      : String;
      Message : Value) return Boolean is
     (if Dasyure_Quotes.Is_Local (Config, To)
      then Dasyure_Storage.Enqueue_Output
        (Config, User, Message, To_String (Config.Baseurl) & "/shared-inbox")
      else Dasyure_Storage.Enqueue_Message (User, Message));

   procedure Say (Event, Reason : String; Item : Dasyure_Quotes.Quote_Record) is
   begin
      Dasyure_Log.Info_XULF
        (Context => "quotes",
         Event   => Event,
         Reason  => Reason,
         File    => Here,
         Line    => 1,
         Site    => "xulf-044f0002-2b7d-4c19-8e35-91a6c0d4f7b2",
         Extra   =>
           Dasyure_Log.Field ("quote", To_String (Item.Quote))
           & Dasyure_Log.Field ("target", To_String (Item.Target))
           & Dasyure_Log.Field ("state", Shown_Name (Item.State))
           & Dasyure_Log.Field ("retry", "false"),
         Required_Fields => "quote,target,state,retry");
   end Say;

   --  Our post carries Stamp from now on, "" for none, and whoever has the
   --  post hears of it.  "updated" does not change: it is no edit.
   function Put_Stamp
     (Config : Server;
      User   : Dasyure_Storage.User;
      Note   : Value;
      Stamp  : String) return Boolean is
     (String_Field (Note, "quoteAuthorization") = Stamp
      or else Dasyure_Queue.Enqueue_Note_Activity
        (Config, User, With_Stamp (Note, Stamp), "Update"));

   ------------
   -- Verify --
   ------------

   procedure Verify (Config : Server; Quote_ID : String) is
      use Dasyure_Quotes;
      Item     : Quote_Record;
      Signer   : Dasyure_Storage.User;
      Document : Value := Create_Null;
      Garbage  : Boolean := False;
      Status   : Integer := 0;
      Now      : constant Long_Long_Integer := Unix_Now;
      Ignored  : Boolean;

      procedure Settle (Answer : Quote_Answer) is
         Before : constant Quote_State := Item.State;
         Asked  : constant Unbounded_String := Item.Stamp;
      begin
         --  What arrived while the stamp was on its way counts more.
         if not Find (Config, Quote_ID, Item) or else Item.Stamp /= Asked then
            return;
         end if;
         Item.State := After (Item.State, Answer);
         Item.Checked := Now;
         if Save (Config, Item) then
            Done (Config, Quote_ID);
            if Item.State /= Before then
               Say ("stamp-read", Answer'Image, Item);
            end if;
         else
            Ignored := Put_Off (Config, Quote_ID, Now + Again_After);
         end if;
      end Settle;
   begin
      if not Find (Config, Quote_ID, Item)
        or else Item.Stamp = ""
        or else Item.State not in Pending | Accepted
        or else Is_Local (Config, Quote_ID)
        or else Is_Local (Config, To_String (Item.Stamp))
      then
         Done (Config, Quote_ID);
         return;
      end if;

      if not Same_Origin (To_String (Item.Stamp), To_String (Item.Author)) then
         Settle (Denied);
         return;
      end if;

      if Dasyure_Actor.Application_Signer (Config, Signer) then
         Status := Dasyure_S2S_HTTP.ActivityPub_Request
           (Config, Signer, To_String (Item.Stamp), Document, Garbage,
            Optional => True);
      end if;

      if Status in 200 .. 299 and then not Garbage then
         Settle
           (if Is_Stamp_Of
                 (Document, To_String (Item.Stamp), Quote_ID,
                  To_String (Item.Target), To_String (Item.Author))
            then Granted
            elsif Item.State = Accepted then Withdrawn
            else Denied);
      elsif Status in 404 | 410 then
         Settle (if Item.State = Accepted then Withdrawn else Denied);
      elsif Item.State = Accepted then
         --  Not reached: it stands until the next weekly look.
         Item.Checked := Now;
         Ignored := Save (Config, Item);
         Done (Config, Quote_ID);
      elsif Item.Checked /= 0 and then Now - Item.Checked > Give_Up then
         Done (Config, Quote_ID);
         Say ("stamp-not-read", "given-up", Item);
      else
         --  A quote that waits keeps when it was first looked for.
         if Item.Checked = 0 then
            Item.Checked := Now;
            Ignored := Save (Config, Item);
         end if;
         Ignored := Put_Off (Config, Quote_ID, Now + Again_After);
      end if;
   end Verify;

   ---------
   -- Run --
   ---------

   --  A quote written here: its question goes out once.
   procedure Ask (Config : Server; Item : in out Dasyure_Quotes.Quote_Record)
   is
      use Dasyure_Quotes;
      Quote_ID : constant String := To_String (Item.Quote);
      Note     : Value;
      User     : Dasyure_Storage.User;
      Ignored  : Boolean;
   begin
      if not Dasyure_Storage.Get_Object (Config, Quote_ID, Note) then
         --  Shown before it is stored; a deleted one is forgotten there.
         Ignored := Put_Off (Config, Quote_ID, Unix_Now + 60);
      elsif Quoted_ID (Note) /= To_String (Item.Target) then
         Forget (Config, Quote_ID);
      elsif Item.State /= Pending or else Item.Checked /= 0
        or else not Open_Actor (Config, Author_Of (Note), User)
      then
         Done (Config, Quote_ID);
      elsif Send
          (Config, User, To_String (Item.Author),
           Msg_Request
             (Note, To_String (Item.Target), To_String (Item.Author)))
      then
         --  An answer may have come meanwhile: only the time is ours.
         if Find (Config, Quote_ID, Item) then
            Item.Checked := Unix_Now;
            if Save (Config, Item) then
               Done (Config, Quote_ID);
               Say ("asked", "quote-of-ours", Item);
            end if;
         end if;
      else
         Ignored := Put_Off (Config, Quote_ID, Unix_Now + Again_After);
      end if;
   end Ask;

   procedure Run (Config : Server) is
      Waiting : ID_Vectors.Vector;
      Old     : ID_Vectors.Vector;
      Now     : constant Long_Long_Integer := Dasyure_Quotes.Unix_Now;

      procedure Collect (Quote_ID : String) is
      begin
         Waiting.Append (Quote_ID);
      end Collect;

      procedure Collect_Old (Item : Dasyure_Quotes.Quote_Record) is
      begin
         if Item.State = Accepted
           and then Now - Item.Checked > Reread
           and then not Dasyure_Quotes.Is_Local (Config, To_String (Item.Quote))
           and then not Dasyure_Quotes.Is_Local (Config, To_String (Item.Stamp))
         then
            Old.Append (To_String (Item.Quote));
         end if;
      end Collect_Old;

      procedure One (Quote_ID : String) is
         Item    : Dasyure_Quotes.Quote_Record;
         Ignored : Boolean;
      begin
         if not Dasyure_Quotes.Find (Config, Quote_ID, Item) then
            Dasyure_Quotes.Done (Config, Quote_ID);
         elsif Dasyure_Quotes.Is_Local (Config, Quote_ID) then
            Ask (Config, Item);
         else
            Verify (Config, Quote_ID);
         end if;
      exception
         when Error : others =>
            --  It waits, and the others go on.
            Ignored := Dasyure_Quotes.Put_Off
              (Config, Quote_ID, Now + Again_After);
            Dasyure_Log.Error_XULF
              (Context => "quotes",
               Event   => "not-looked-at",
               Reason  => Ada.Exceptions.Exception_Name (Error),
               File    => Here,
               Line    => 1,
               Site    => "xulf-044f0003-7e52-4d08-b1c6-3fa85e279d40",
               Extra   =>
                 Dasyure_Log.Field ("quote", Quote_ID)
                 & Dasyure_Log.Field ("retry", "true"),
               Required_Fields => "quote,retry");
      end One;
   begin
      if Ada.Calendar.Clock - Last_Run < Every then
         return;
      end if;
      Last_Run := Ada.Calendar.Clock;

      if Now - Last_Reread > Day then
         Last_Reread := Now;
         Dasyure_Quotes.For_Each (Config, Collect_Old'Access);
         for Quote_ID of Old loop
            exit when not Dasyure_Quotes.Put_Off (Config, Quote_ID, Now);
         end loop;
      end if;

      --  The names first: their files are removed as they are done.
      Dasyure_Quotes.For_Each_Due (Config, At_Once, Collect'Access);
      for Quote_ID of Waiting loop
         One (Quote_ID);
      end loop;
   exception
      when Error : others =>
         Dasyure_Log.Error_XULF
           (Context => "quotes",
            Event   => "run-failed",
            Reason  => Ada.Exceptions.Exception_Name (Error),
            File    => Here,
            Line    => 1,
            Site    => "xulf-044f0004-0d6b-4f93-a7e8-c25b81f4396e",
            Extra   => Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "retry");
   end Run;

   -------------
   -- Answers --
   -------------

   function Answer_Request
     (Config  : Server;
      User    : Dasyure_Storage.User;
      Actor   : String;
      Request : Value;
      Notify  : out Dasyure_Storage.Text) return Boolean
   is
      use Dasyure_Quotes;
      use type Dasyure_Delete_Evidence.Evidence_State;
      Owner    : constant String := To_String (User.Actor);
      Target   : constant String := ID_Of (Field (Request, "object"));
      Quote_ID : constant String := ID_Of (Field (Request, "instrument"));
      Stamp    : constant String := Stamp_ID (Owner, Quote_ID);
      Quote    : Value := Field (Request, "instrument");
      Post     : Value;
      Stored   : Value := Create_Null;
      Evidence : Dasyure_Delete_Evidence.Evidence_State;
      Item     : Quote_Record;
      Known    : Boolean;
      Granted  : Boolean;
      Status   : Integer;
   begin
      Notify := Null_Unbounded_String;
      if Quote_ID = ""
        or else not Dasyure_Storage.Get_Object (Config, Target, Post)
        or else Author_Of (Post) /= Owner
        --  A post of somebody else's, whatever it is said to be.
        or else not Same_Origin (Quote_ID, Actor)
      then
         return True;
      end if;

      Dasyure_Delete_Evidence.Probe (Config, Quote_ID, Stored, Evidence);
      if Evidence = Dasyure_Delete_Evidence.Evidence_Lookup_Error then
         return False;
      elsif Evidence = Dasyure_Delete_Evidence.Evidence_Deleted
        or else (Evidence = Dasyure_Delete_Evidence.Evidence_Live
                 and then Author_Of (Stored) /= Actor)
      then
         return True;
      end if;

      if not Is_Quote_By (Quote, Actor, Target) then
         Status := Dasyure_S2S_HTTP.ActivityPub_Request
           (Config, User, Quote_ID, Quote);
         if Status not in 200 .. 299 and then Status not in 400 .. 499 then
            return False;
         end if;
      end if;

      Known := Find (Config, Quote_ID, Item) and then Item.Target = Target;
      Granted := Is_Quote_By (Quote, Actor, Target)
        and then String_Field (Quote, "id") = Quote_ID
        and then May_Quote
          (Policy      => Policy_Of (To_String (User.Quote_Policy)),
           Open        => Is_Open (Post),
           Same_Author => False,
           Follower    => Dasyure_Storage.Is_Follower (User, Actor),
           Refused     =>
             Dasyure_Storage.Is_Silenced (User, Actor)
             or else (Known and then Item.State = Revoked));

      if Granted
        and then not (Known and then Item.State = Accepted
                      and then Item.Stamp = Stamp)
      then
         if Evidence = Dasyure_Delete_Evidence.Evidence_Absent
           and then not Dasyure_Storage.Add_Object (Config, Quote_ID, Quote)
         then
            return False;
         end if;
         Item :=
           (Quote   => To_Unbounded_String (Quote_ID),
            Target  => To_Unbounded_String (Target),
            Author  => User.Actor,
            Stamp   => To_Unbounded_String (Stamp),
            State   => Accepted,
            Checked => Unix_Now);
         if not Save (Config, Item) then
            return False;
         end if;
         Notify := Item.Quote;
         Say ("granted", "policy", Item);
      end if;

      return Send
        (Config, User, Actor,
         Msg_Answer
           (Request, Quote_ID, Owner, (if Granted then Stamp else "")));
   end Answer_Request;

   function Take_Answer
     (Config  : Server;
      User    : Dasyure_Storage.User;
      Actor   : String;
      Message : Value) return Boolean
   is
      use Dasyure_Quotes;
      Quote_ID : constant String := Asked_Quote (Field (Message, "object"));
      Yes      : constant Boolean := String_Field (Message, "type") = "Accept";
      Stamp    : constant String := ID_Of (Field (Message, "result"));
      Item     : Quote_Record;
      Note     : Value;
   begin
      if not Is_Local (Config, Quote_ID)
        or else not Find (Config, Quote_ID, Item)
        or else Item.Author /= Actor
        or else not Dasyure_Storage.Get_Object (Config, Quote_ID, Note)
        or else Author_Of (Note) /= To_String (User.Actor)
        --  A yes without a stamp, or with somebody else's, is no yes.
        or else (Yes and then (Stamp = ""
                               or else not Same_Origin (Stamp, Actor)))
      then
         return True;
      end if;
      Item.State := After (Item.State, (if Yes then Granted else Denied));
      if Item.State = Accepted then
         Item.Stamp := To_Unbounded_String (Stamp);
      end if;
      if not Save (Config, Item) then
         return False;
      end if;
      Say ("answered", (if Yes then "accept" else "reject"), Item);
      return Put_Stamp
        (Config, User, Note,
         (if Item.State = Accepted then Stamp else ""));
   end Take_Answer;

   ----------------
   -- Withdrawal --
   ----------------

   function Withdraw
     (Config   : Server;
      User     : Dasyure_Storage.User;
      Quote_ID : String;
      Known    : out Boolean) return Boolean
   is
      use Dasyure_Quotes;
      Item   : Quote_Record;
      Quote  : Value := Create_Null;
      Writer : Dasyure_Storage.User;
      Stored : Boolean;
   begin
      Known := Find (Config, Quote_ID, Item)
        and then Item.Author = User.Actor
        and then Item.Stamp /= "";
      if not Known then
         return True;
      end if;
      Item.State := After (Item.State, Withdrawn);
      if not Save (Config, Item) then
         return False;
      end if;
      Say ("withdrawn", "by-the-quoted-author", Item);
      Stored := Dasyure_Storage.Get_Object (Config, Quote_ID, Quote);
      return
        (not Stored
         or else not Open_Actor (Config, Author_Of (Quote), Writer)
         or else Put_Stamp (Config, Writer, Quote, ""))
        and then Dasyure_Storage.Enqueue_Message
          (User,
           Msg_Withdrawal
             (To_String (Item.Stamp), To_String (User.Actor),
              (if Stored then Author_Of (Quote) else "")));
   end Withdraw;

   --  The Delete itself goes on to whoever has our post: they know it by
   --  the stamp, and read that again.
   function Forward
     (Config  : Server;
      User    : Dasyure_Storage.User;
      Note    : Value;
      Message : Value) return Boolean
   is
      Readers : constant Value :=
        Dasyure_Queue.Delivery_Recipients (Config, User, Note);
      Inboxes : ID_Vectors.Vector;
   begin
      for Index in 1 .. Length (Readers) loop
         declare
            Reader : constant String := Get (Get (Readers, Index));
            Inbox  : constant String :=
              (if Dasyure_Quotes.Is_Local (Config, Reader) then ""
               else Dasyure_S2S_HTTP.Get_Actor_Inbox (Config, User, Reader));
         begin
            if Inbox /= "" and then not Inboxes.Contains (Inbox) then
               Inboxes.Append (Inbox);
            end if;
         end;
      end loop;
      return (for all Inbox of Inboxes =>
                Dasyure_Storage.Enqueue_Output (Config, User, Message, Inbox));
   end Forward;

   function Take_Withdrawal
     (Config  : Server;
      Actor   : String;
      Signed  : Boolean;
      Message : Value) return Boolean
   is
      use Dasyure_Quotes;
      Stamp  : constant String := ID_Of (Field (Message, "object"));
      Item   : Quote_Record;
      Note   : Value;
      Writer : Dasyure_Storage.User;
   begin
      if not Find_By_Stamp (Config, Stamp, Item)
        --  Ours are taken back here, never by a message.
        or else Is_Local (Config, Stamp)
      then
         return True;
      elsif not Signed or else Item.Author /= Actor then
         return Item.State /= Accepted
           or else Is_Local (Config, To_String (Item.Quote))
           or else Put_Off (Config, To_String (Item.Quote), 0);
      end if;

      if Item.State /= Revoked then
         --  A quote of ours: said onwards before the state is kept, so a
         --  step that fails is done again.
         if Is_Local (Config, To_String (Item.Quote))
           and then Dasyure_Storage.Get_Object
             (Config, To_String (Item.Quote), Note)
           and then Open_Actor (Config, Author_Of (Note), Writer)
           and then not (Put_Stamp (Config, Writer, Note, "")
                         and then Forward (Config, Writer, Note, Message))
         then
            return False;
         end if;
         Item.State := After (Item.State, Withdrawn);
         if not Save (Config, Item) then
            return False;
         end if;
         Say ("withdrawn", "delete-received", Item);
      end if;
      Done (Config, To_String (Item.Quote));
      return True;
   end Take_Withdrawal;

end Dasyure_Quote_Consent;
