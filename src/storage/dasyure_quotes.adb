with Ada.Calendar.Conversions;
with Ada.Characters.Handling;
with Ada.Directories;
with Ada.Strings.Fixed;
with Interfaces;

with GNAT.MD5;

with Dasyure_FS;
with Dasyure_Log;
with Dasyure_URL_Helpers;

package body Dasyure_Quotes is
   use Dasyure_JSON;
   use type Dasyure_JSON.Value_Kind;

   Here : constant String := "src/storage/dasyure_quotes.adb";
   AS   : constant String := "https://www.w3.org/ns/activitystreams";

   function Root (Config : Dasyure_Server_Config.Server_Config)
     return String is (To_String (Config.Basedir));
   function Folder (Config : Dasyure_Server_Config.Server_Config)
     return String is (Ada.Directories.Compose (Root (Config), "quotes"));
   function Stamps (Config : Dasyure_Server_Config.Server_Config)
     return String is (Ada.Directories.Compose (Folder (Config), "stamps"));
   function To_Do (Config : Dasyure_Server_Config.Server_Config)
     return String is (Ada.Directories.Compose (Folder (Config), "todo"));

   function Key (ID : String) return String is (GNAT.MD5.Digest (ID));
   function Is_Key (Name : String) return Boolean is
     (Name'Length = 32
      and then (for all C of Name => C in '0' .. '9' | 'a' .. 'f'));

   function Record_Path
     (Config : Dasyure_Server_Config.Server_Config; Name : String)
     return String is (Folder (Config) & "/" & Name & ".json");

   function Unix_Now return Long_Long_Integer is
     (Long_Long_Integer
        (Ada.Calendar.Conversions.To_Unix_Time (Ada.Calendar.Clock)));

   --  An id, or an object that has one.
   function ID_In (Object : Value; Name : String) return String is
      Item : constant Value := Field (Object, Name);
   begin
      return (if Kind (Item) = String_Value then Get (Item)
              elsif Kind (Item) = Object_Value then String_Field (Item, "id")
              else "");
   end ID_In;

   function Read_File
     (Config : Dasyure_Server_Config.Server_Config; Path : String)
     return String is
     (if Dasyure_FS.Exists_Under (Root (Config), Path)
      then Dasyure_FS.Read_Text_File_Under (Root (Config), Path) else "");

   function Load
     (Config : Dasyure_Server_Config.Server_Config;
      Name   : String;
      Item   : out Quote_Record) return Boolean
   is
      Text : constant String := Read_File (Config, Record_Path (Config, Name));
      Data : Value;
   begin
      Item := (others => <>);
      if Text = "" then
         return False;
      end if;
      Data := Read (Text);
      Item.Quote  := To_Unbounded_String (String_Field (Data, "quote"));
      Item.Target := To_Unbounded_String (String_Field (Data, "target"));
      Item.Author := To_Unbounded_String (String_Field (Data, "author"));
      Item.Stamp  := To_Unbounded_String (String_Field (Data, "stamp"));
      Item.State  := Quote_State'Value (String_Field (Data, "state"));
      Item.Checked :=
        (if Kind (Field (Data, "checked")) = Integer_Value
         then Get (Field (Data, "checked")) else 0);
      return Item.Quote /= "";
   exception
      when others =>
         Item := (others => <>);
         return False;
   end Load;

   function Find
     (Config   : Dasyure_Server_Config.Server_Config;
      Quote_ID : String;
      Item     : out Quote_Record) return Boolean is
     (Load (Config, Key (Quote_ID), Item) and then Item.Quote = Quote_ID);

   function Find_By_Stamp
     (Config : Dasyure_Server_Config.Server_Config;
      Stamp  : String;
      Item   : out Quote_Record) return Boolean
   is
      Quote_ID : constant String :=
        (if Stamp = "" then ""
         else Read_File (Config, Stamps (Config) & "/" & Key (Stamp)));
   begin
      Item := (others => <>);
      return Quote_ID /= ""
        and then Find (Config, Quote_ID, Item)
        and then Item.Stamp = Stamp;
   end Find_By_Stamp;

   function Find_Given
     (Config : Dasyure_Server_Config.Server_Config;
      Author : String;
      Key    : String;
      Item   : out Quote_Record) return Boolean is
   begin
      Item := (others => <>);
      return Is_Key (Key)
        and then Load (Config, Key, Item)
        and then Item.State = Accepted
        and then Item.Author = Author
        and then Item.Stamp = Author & "/q/" & Key;
   end Find_Given;

   function Save
     (Config : Dasyure_Server_Config.Server_Config;
      Item   : Quote_Record) return Boolean
   is
      Data  : Value := Create_Object;
      Stamp : constant String := To_String (Item.Stamp);
      Saved : Boolean;
   begin
      Set_Field (Data, "quote", To_String (Item.Quote));
      Set_Field (Data, "target", To_String (Item.Target));
      Set_Field (Data, "author", To_String (Item.Author));
      Set_Field (Data, "stamp", Stamp);
      Set_Field (Data, "state", Shown_Name (Item.State));
      Set_Field
        (Data, "checked", Create (Interfaces.Integer_64 (Item.Checked)));
      Saved := Dasyure_FS.Create_Path_Under (Root (Config), Stamps (Config))
        and then
          (Stamp = ""
           or else Dasyure_FS.Write_Durable_Exact_Storage_File_Under
             (Root (Config), Stamps (Config) & "/" & Key (Stamp),
              To_String (Item.Quote)))
        and then Dasyure_FS.Write_Durable_Exact_Storage_File_Under
          (Root (Config), Record_Path (Config, Key (To_String (Item.Quote))),
           Write (Data));
      if not Saved then
         Dasyure_Log.Error_XULF
           (Context => "quotes",
            Event   => "record-not-saved",
            Reason  => "write-failed",
            File    => Here,
            Line    => 1,
            Site    => "xulf-044f0001-5c1e-4b7a-9a42-6d3f0b8e1c27",
            Extra   =>
              Dasyure_Log.Field ("quote", To_String (Item.Quote))
              & Dasyure_Log.Field ("target", To_String (Item.Target))
              & Dasyure_Log.Field ("retry", "true"),
            Required_Fields => "quote,target,retry");
      end if;
      return Saved;
   end Save;

   procedure Remove
     (Config : Dasyure_Server_Config.Server_Config; Path : String)
   is
      Ignored : constant Boolean :=
        not Dasyure_FS.Exists_Under (Root (Config), Path)
        or else Dasyure_FS.Durable_Delete_Storage_File_Under
          (Root (Config), Path);
   begin
      null;
   end Remove;

   procedure Forget
     (Config   : Dasyure_Server_Config.Server_Config;
      Quote_ID : String)
   is
      Item : Quote_Record;
   begin
      if Find (Config, Quote_ID, Item) then
         if Item.Stamp /= "" then
            Remove
              (Config, Stamps (Config) & "/" & Key (To_String (Item.Stamp)));
         end if;
         Done (Config, Quote_ID);
         Remove (Config, Record_Path (Config, Key (Quote_ID)));
      end if;
   end Forget;

   function Is_Local
     (Config : Dasyure_Server_Config.Server_Config;
      URL    : String) return Boolean
   is
      Base : constant String := To_String (Config.Baseurl) & "/";
   begin
      return URL'Length > Base'Length
        and then URL (URL'First .. URL'First + Base'Length - 1) = Base;
   end Is_Local;

   procedure Expect
     (Config        : Dasyure_Server_Config.Server_Config;
      Quote_ID      : String;
      Target        : String;
      Author        : String;
      Target_Author : String;
      Stamp         : String)
   is
      --  Consent given here, or asked for here, is not read off the post.
      Read_It : constant Boolean :=
        not Is_Local (Config, Quote_ID)
        and then not Is_Local (Config, Target_Author);
      Claimed : constant String := (if Read_It then Stamp else "");
      Known   : Quote_Record;
      Same    : Boolean;
   begin
      if Quote_ID = "" or else Target = "" or else Target_Author = ""
        or else Author = Target_Author
      then
         return;
      end if;
      Same := Find (Config, Quote_ID, Known) and then Known.Target = Target;
      if Same
        and then (not Read_It
                  or else Known.Stamp = Claimed
                  or else (Claimed = ""
                           and then Known.State in Rejected | Revoked))
      then
         return;
      end if;
      Forget (Config, Quote_ID);
      if Save
          (Config,
           (Quote   => To_Unbounded_String (Quote_ID),
            Target  => To_Unbounded_String (Target),
            Author  => To_Unbounded_String (Target_Author),
            Stamp   => To_Unbounded_String (Claimed),
            State   => Pending,
            Checked => 0))
        and then (Claimed /= "" or else Is_Local (Config, Quote_ID))
        and then not Put_Off (Config, Quote_ID, 0)
      then
         --  The record stays, and the post waits: asked again when the
         --  post is next edited.
         Dasyure_Log.Warn_XULF
           (Context => "quotes",
            Event   => "not-queued",
            Reason  => "write-failed",
            File    => Here,
            Line    => 1,
            Site    => "xulf-044f0005-93ad-4e26-8b50-6d1c7fe2a948",
            Extra   =>
              Dasyure_Log.Field ("quote", Quote_ID)
              & Dasyure_Log.Field ("target", Target)
              & Dasyure_Log.Field ("retry", "false"),
            Required_Fields => "quote,target,retry");
      end if;
   end Expect;

   function Current_State
     (Config        : Dasyure_Server_Config.Server_Config;
      Quote_ID      : String;
      Target        : String;
      Author        : String;
      Target_Author : String) return Quote_State
   is
      Item : Quote_Record;
   begin
      if Author /= "" and then Author = Target_Author then
         return Accepted;
      elsif Find (Config, Quote_ID, Item) and then Item.Target = Target then
         return Item.State;
      else
         return Pending;
      end if;
   end Current_State;

   function Put_Off
     (Config   : Dasyure_Server_Config.Server_Config;
      Quote_ID : String;
      Due      : Long_Long_Integer) return Boolean is
     (Dasyure_FS.Create_Path_Under (Root (Config), To_Do (Config))
      and then Dasyure_FS.Write_Durable_Exact_Storage_File_Under
        (Root (Config), To_Do (Config) & "/" & Key (Quote_ID),
         Ada.Strings.Fixed.Trim (Due'Image, Ada.Strings.Both)
         & ASCII.LF & Quote_ID));

   procedure Done
     (Config   : Dasyure_Server_Config.Server_Config;
      Quote_ID : String) is
   begin
      Remove (Config, To_Do (Config) & "/" & Key (Quote_ID));
   end Done;

   procedure For_Each_Due
     (Config  : Dasyure_Server_Config.Server_Config;
      Limit   : Positive;
      Process : not null access procedure (Quote_ID : String))
   is
      Now  : constant Long_Long_Integer := Unix_Now;
      Seen : Natural := 0;

      procedure One (Name : String) is
      begin
         if Seen < Limit and then Is_Key (Name) then
            declare
               Text : constant String :=
                 Read_File (Config, To_Do (Config) & "/" & Name);
               Cut  : constant Natural :=
                 Ada.Strings.Fixed.Index (Text, "" & ASCII.LF);
            begin
               if Cut > 0
                 and then Long_Long_Integer'Value
                   (Text (Text'First .. Cut - 1)) <= Now
               then
                  Seen := Seen + 1;
                  Process (Text (Cut + 1 .. Text'Last));
               end if;
            end;
         end if;
      end One;

      Ignored : Boolean;
   begin
      if Dasyure_FS.Exists (To_Do (Config)) then
         Ignored := Dasyure_FS.Scan_Names_Under (To_Do (Config), One'Access);
      end if;
   end For_Each_Due;

   procedure For_Each
     (Config  : Dasyure_Server_Config.Server_Config;
      Process : not null access procedure (Item : Quote_Record))
   is
      procedure One (Name : String) is
         Item : Quote_Record;
      begin
         if Name'Length = 37
           and then Load (Config, Name (Name'First .. Name'First + 31), Item)
         then
            Process (Item);
         end if;
      end One;

      Ignored : Boolean;
   begin
      if Dasyure_FS.Exists (Folder (Config)) then
         Ignored := Dasyure_FS.Scan_Names_Under (Folder (Config), One'Access);
      end if;
   end For_Each;

   function Quoted_ID (Object : Value) return String is
      function Named (Name : String) return String is
         ID : constant String := ID_In (Object, Name);
      begin
         return (if Ada.Strings.Fixed.Head (ID, 8) = "https://"
                   or else Ada.Strings.Fixed.Head (ID, 7) = "http://"
                 then ID else "");
      end Named;
   begin
      if Kind (Object) /= Object_Value then
         return "";
      end if;
      return
        (if Named ("quote") /= "" then Named ("quote")
         elsif Named ("quoteUri") /= "" then Named ("quoteUri")
         elsif Named ("quoteUrl") /= "" then Named ("quoteUrl")
         else Named ("_misskey_quote"));
   end Quoted_ID;

   function Stamp_ID (Author, Quote_ID : String) return String is
     (Author & "/q/" & Key (Quote_ID));

   --  A term of the context whose value is an id.
   procedure Add_Term (Terms : in out Value; Name, IRI : String) is
      Term : Value := Create_Object;
   begin
      Set_Field (Term, "@id", IRI);
      Set_Field (Term, "@type", String'("@id"));
      Set_Field (Terms, Name, Term);
   end Add_Term;

   function Context return Value is
      FEP    : constant String := "https://w3id.org/fep/044f#";
      Terms  : Value := Create_Object;
      Result : Value := Create_Array;
   begin
      Set_Field (Terms, "gts", String'("https://gotosocial.org/ns#"));
      Set_Field (Terms, "QuoteRequest", FEP & "QuoteRequest");
      Set_Field (Terms, "QuoteAuthorization", FEP & "QuoteAuthorization");
      Add_Term (Terms, "quote", FEP & "quote");
      Add_Term (Terms, "quoteAuthorization", FEP & "quoteAuthorization");
      Set_Field
        (Terms, "quoteUri", String'("http://fedibird.com/ns#quoteUri"));
      Set_Field
        (Terms, "_misskey_quote",
         String'("https://misskey-hub.net/ns#_misskey_quote"));
      Add_Term (Terms, "interactionPolicy", "gts:interactionPolicy");
      Add_Term (Terms, "canQuote", "gts:canQuote");
      Add_Term (Terms, "automaticApproval", "gts:automaticApproval");
      Add_Term (Terms, "manualApproval", "gts:manualApproval");
      Add_Term (Terms, "interactingObject", "gts:interactingObject");
      Add_Term (Terms, "interactionTarget", "gts:interactionTarget");
      Append (Result, Create (AS));
      Append (Result, Terms);
      return Result;
   end Context;

   function Stamp_JSON (Item : Quote_Record) return Value is
      Result : Value := Create_Object;
   begin
      Set_Field (Result, "@context", Context);
      Set_Field (Result, "type", String'("QuoteAuthorization"));
      Set_Field (Result, "id", To_String (Item.Stamp));
      Set_Field (Result, "attributedTo", To_String (Item.Author));
      Set_Field (Result, "interactingObject", To_String (Item.Quote));
      Set_Field (Result, "interactionTarget", To_String (Item.Target));
      return Result;
   end Stamp_JSON;

   function Is_Stamp_Of
     (Document : Value;
      ID       : String;
      Quote_ID : String;
      Target   : String;
      Author   : String) return Boolean
   is
      function Host (URL : String) return String is
        (Ada.Characters.Handling.To_Lower
           (Dasyure_URL_Helpers.Host_Part (URL)));
   begin
      return Kind (Document) = Object_Value
        and then ID /= ""
        and then Author /= ""
        and then Valid_Stamp
          (Is_Authorization =>
             String_Field (Document, "type") = "QuoteAuthorization"
             and then String_Field (Document, "id") = ID,
           Same_Host      => Host (ID) = Host (Author),
           Quote_Matches  => ID_In (Document, "interactingObject") = Quote_ID,
           Target_Matches => ID_In (Document, "interactionTarget") = Target,
           Author_Matches => ID_In (Document, "attributedTo") = Author);
   end Is_Stamp_Of;

   function Interaction_Policy
     (Actor : String; Policy : Quote_Policy) return Value
   is
      Allowed : Value := Create_Array;
      Quoting : Value := Create_Object;
      Result  : Value := Create_Object;
   begin
      Append
        (Allowed,
         Create
           (String'(case Policy is
               when Everyone       => AS & "#Public",
               when Followers_Only => Actor & "/followers",
               when Nobody         => Actor)));
      Set_Field (Quoting, "automaticApproval", Allowed);
      Set_Field (Result, "canQuote", Quoting);
      return Result;
   end Interaction_Policy;

end Dasyure_Quotes;
