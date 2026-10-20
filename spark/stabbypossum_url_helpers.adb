package body Stabbypossum_URL_Helpers
  with SPARK_Mode
is

   function Find_First_Char (S : String; Target : Character) return Natural is
   begin
      for Index in S'Range loop
         if S (Index) = Target then
            return Index;
         end if;

         pragma Loop_Invariant
           (for all Seen in S'First .. Index => S (Seen) /= Target);
      end loop;

      return 0;
   end Find_First_Char;

   function Find_Scheme_Separator (URL : String) return Natural is
   begin
      if URL'Length < 3 then
         return 0;
      end if;

      for Index in URL'First .. URL'Last - 2 loop
         if URL (Index) = ':'
           and then URL (Index + 1) = '/'
           and then URL (Index + 2) = '/'
         then
            return Index;
         end if;

         pragma Loop_Invariant
           (for all Seen in URL'First .. Index =>
              not (Seen + 2 <= URL'Last
                   and then URL (Seen) = ':'
                   and then URL (Seen + 1) = '/'
                   and then URL (Seen + 2) = '/'));
      end loop;

      return 0;
   end Find_Scheme_Separator;

   function Strip_Scheme (URL : String) return String is
   begin
      if Stabbypossum_String_Helpers.Starts_With (URL, "http://") then
         return URL (URL'First + 7 .. URL'Last);
      elsif Stabbypossum_String_Helpers.Starts_With (URL, "https://") then
         return URL (URL'First + 8 .. URL'Last);
      end if;

      return URL;
   end Strip_Scheme;

   function Method_Lower (Method : String) return String is
   begin
      if Method = "POST" then
         return "post";
      end if;

      return "get";
   end Method_Lower;

   function Host_Part (URL : String) return String is
      No_Scheme : constant String := Strip_Scheme (URL);
      Slash     : constant Natural := Find_First_Char (No_Scheme, '/');
   begin
      if Slash = 0 then
         return No_Scheme;
      end if;

      return No_Scheme (No_Scheme'First .. Slash - 1);
   end Host_Part;

   function Target_Part (URL : String) return String is
      No_Scheme : constant String := Strip_Scheme (URL);
      Slash     : constant Natural := Find_First_Char (No_Scheme, '/');
   begin
      if Slash = 0 then
         return "";
      end if;

      return No_Scheme (Slash + 1 .. No_Scheme'Last);
   end Target_Part;

   function URL_Base (URL : String) return String is
      Scheme_End : constant Natural := Find_Scheme_Separator (URL);
   begin
      if Scheme_End = 0 then
         return "";
      end if;

      declare
         Host_Start : constant Positive := Scheme_End + 3;
         Slash_Rel  : constant Natural :=
           Find_First_Char (URL (Host_Start .. URL'Last), '/');
      begin
         if Slash_Rel = 0 then
            return URL;
         end if;

         return URL (URL'First .. Slash_Rel - 1);
      end;
   end URL_Base;

   function Absolute_Endpoint (Target, Endpoint : String) return String is
   begin
      if Stabbypossum_String_Helpers.Starts_With (Endpoint, "https://")
        or else Stabbypossum_String_Helpers.Starts_With (Endpoint, "http://")
      then
         return Endpoint;
      end if;

      declare
         Base : constant String := URL_Base (Target);
      begin
         if Base = "" then
            return "";
         end if;

         return Base & Endpoint;
      end;
   end Absolute_Endpoint;

   function Resolve_Site_Relative_URL (Target, Value : String) return String is
   begin
      if Stabbypossum_String_Helpers.Starts_With (Value, "/") then
         return Absolute_Endpoint (Target, Value);
      end if;

      return Value;
   end Resolve_Site_Relative_URL;

   function Site_Relative_Resolution_Input_Accepted
     (Target, Value : String) return Boolean is
   begin
      return Target'First = 1
        and then Target'Length <= Max_URL_Length
        and then Value'Length <= Max_URL_Length;
   end Site_Relative_Resolution_Input_Accepted;

   function Hostname_From_URL (URL : String) return String is
      Start : Natural := URL'First;
   begin
      if URL'Length = 0 then
         return "";
      end if;

      if Stabbypossum_String_Helpers.Starts_With (URL, "https://") then
         Start := URL'First + 8;
      elsif Stabbypossum_String_Helpers.Starts_With (URL, "http://") then
         Start := URL'First + 7;
      end if;

      if Start > URL'Last then
         return "";
      end if;

      declare
         Slash : constant Natural :=
           Find_First_Char (URL (Start .. URL'Last), '/');
      begin
         if Slash = 0 then
            return URL (Start .. URL'Last);
         end if;

         return URL (Start .. Slash - 1);
      end;
   end Hostname_From_URL;

   function Find_Last_Char (S : String; Target : Character) return Natural
     with
       Global => null,
       Post =>
         (if Find_Last_Char'Result /= 0 then
            Find_Last_Char'Result in S'Range
            and then S (Find_Last_Char'Result) = Target);

   function Find_Last_Char (S : String; Target : Character) return Natural is
   begin
      for Index in reverse S'Range loop
         if S (Index) = Target then
            return Index;
         end if;

         pragma Loop_Invariant
           (for all Seen in Index .. S'Last => S (Seen) /= Target);
      end loop;

      return 0;
   end Find_Last_Char;

   function Strip_Port (Authority : String) return String is
   begin
      if Authority'Length = 0 then
         return Authority;
      end if;

      if Authority (Authority'First) = '[' then
         declare
            Close : constant Natural := Find_First_Char (Authority, ']');
         begin
            if Close = 0 then
               return Authority;
            end if;

            return Authority (Authority'First + 1 .. Close - 1);
         end;
      end if;

      declare
         Colon : constant Natural := Find_Last_Char (Authority, ':');
      begin
         if Colon = 0 or else Colon = Authority'Last then
            return Authority;
         end if;

         declare
            All_Digits : Boolean := True;
         begin
            for Index in Colon + 1 .. Authority'Last loop
               if Authority (Index) not in '0' .. '9' then
                  All_Digits := False;
               end if;
            end loop;

            if not All_Digits then
               return Authority;
            end if;

            return Authority (Authority'First .. Colon - 1);
         end;
      end;
   end Strip_Port;

   function Normalize_Host (Host : String) return String is
      No_Port : constant String := Strip_Port (Host);
      No_Dot  : constant String :=
        (if No_Port'Length > 0 and then No_Port (No_Port'Last) = '.'
         then No_Port (No_Port'First .. No_Port'Last - 1)
         else No_Port);
      Result : String (No_Dot'Range);
   begin
      for I in No_Dot'Range loop
         if No_Dot (I) in 'A' .. 'Z' then
            Result (I) := Character'Val
              (Character'Pos (No_Dot (I)) - Character'Pos ('A')
               + Character'Pos ('a'));
         else
            Result (I) := No_Dot (I);
         end if;
      end loop;

      return Result;
   end Normalize_Host;

   function Strip_Account_Query (Query : String) return String is
   begin
      if Query'Length = 0 then
         return "";
      end if;

      declare
         First : Natural := Query'First;
         Last  : Natural := Query'Last;
      begin
         while First <= Last
           and then
             (Query (First) = '@'
              or else Query (First) = '.'
              or else Query (First) = '!')
         loop
            First := First + 1;
            pragma Loop_Invariant (First in Query'First .. Query'Last + 1);
         end loop;

         while Last >= First
           and then (Query (Last) = '@' or else Query (Last) = '.')
         loop
            Last := Last - 1;
            pragma Loop_Invariant (Last in Query'First - 1 .. Query'Last);
         end loop;

         if Last < First then
            return "";
         end if;

         return Query (First .. Last);
      end;
   end Strip_Account_Query;

   function Last_URL_Component (URL : String) return String is
   begin
      for Pos in reverse URL'Range loop
         if URL (Pos) = '/' then
            if Pos = URL'Last then
               return "";
            end if;

            return URL (Pos + 1 .. URL'Last);
         end if;

         pragma Loop_Invariant
           (for all Seen in Pos .. URL'Last => URL (Seen) /= '/');
      end loop;

      return URL;
   end Last_URL_Component;

   function Strip_Key_Fragment (Key_ID : String) return String is
      Hash : constant Natural := Find_First_Char (Key_ID, '#');
   begin
      if Hash = 0 then
         return Key_ID;
      end if;

      return Key_ID (Key_ID'First .. Hash - 1);
   end Strip_Key_Fragment;

   function Account_Start (Resource : String) return Positive
     with
       Global => null,
       Pre =>
         Resource'First = 1
         and then Resource'Length in 1 .. Max_Account_Resource_Length,
       Post => Account_Start'Result <= Resource'Last + 1
   is
   begin
      if Stabbypossum_String_Helpers.Starts_With (Resource, "acct:") then
         declare
            After_Prefix : constant Positive := Resource'First + 5;
         begin
            if After_Prefix <= Resource'Last
              and then Resource (After_Prefix) = '@'
            then
               return After_Prefix + 1;
            end if;

            return After_Prefix;
         end;
      elsif Resource (Resource'First) = '@' then
         return Resource'First + 1;
      end if;

      return Resource'First;
   end Account_Start;

   function Account_Separator (Resource : String) return Natural
     with
       Global => null,
       Pre =>
         Resource'First = 1
         and then Resource'Length in 1 .. Max_Account_Resource_Length,
       Post =>
         Account_Separator'Result = 0
         or else Account_Separator'Result in
                   Account_Start (Resource) .. Resource'Last
   is
      Start : constant Positive := Account_Start (Resource);
   begin
      if Start > Resource'Last then
         return 0;
      end if;

      return Find_First_Char (Resource (Start .. Resource'Last), '@');
   end Account_Separator;

   function Account_Split_Valid (Resource : String) return Boolean is
      Start     : constant Positive := Account_Start (Resource);
      Separator : constant Natural := Account_Separator (Resource);
   begin
      return
        Separator /= 0
        and then Separator /= Start
        and then Separator /= Resource'Last;
   end Account_Split_Valid;

   function Account_Split_UID (Resource : String) return String is
      Start     : constant Positive := Account_Start (Resource);
      Separator : constant Natural := Account_Separator (Resource);
   begin
      return Resource (Start .. Separator - 1);
   end Account_Split_UID;

   function Account_Split_Host (Resource : String) return String is
      Separator : constant Natural := Account_Separator (Resource);
   begin
      return Resource (Separator + 1 .. Resource'Last);
   end Account_Split_Host;

   function Resource_Is_URL_Form (Resource : String) return Boolean is
   begin
      return
        Stabbypossum_String_Helpers.Starts_With (Resource, "https://")
        or else Stabbypossum_String_Helpers.Starts_With (Resource, "http://");
   end Resource_Is_URL_Form;

   function Resource_URL_Last_Slash (Resource : String) return Natural
     with
       Global => null,
       Pre =>
         Resource'First = 1
         and then Resource'Length <= Max_URL_Length
         and then Resource_Is_URL_Form (Resource),
       Post =>
         Resource_URL_Last_Slash'Result = 0
         or else Resource_URL_Last_Slash'Result in Resource'Range
   is
      Found : Natural := 0;
   begin
      for Pos in Resource'Range loop
         if Resource (Pos) = '/' then
            Found := Pos;
         end if;

         pragma Loop_Invariant
           (Found = 0 or else Found in Resource'First .. Pos);
      end loop;

      return Found;
   end Resource_URL_Last_Slash;

   function Resource_URL_Valid (Resource : String) return Boolean is
      Scheme_End : constant Natural := Find_Scheme_Separator (Resource);
      Slash      : constant Natural := Resource_URL_Last_Slash (Resource);
      Host_Start : Natural;
   begin
      if Scheme_End = 0 or else Slash = 0 or else Slash = Resource'Last then
         return False;
      end if;

      Host_Start := Scheme_End + 3;

      return Host_Start <= Resource'Last and then Resource (Host_Start) /= '/';
   end Resource_URL_Valid;

   function Resource_URL_UID (Resource : String) return String is
      Slash : constant Natural := Resource_URL_Last_Slash (Resource);
   begin
      return Resource (Slash + 1 .. Resource'Last);
   end Resource_URL_UID;

   function Resource_URL_Host (Resource : String) return String is
      Scheme_End : constant Natural := Find_Scheme_Separator (Resource);
   begin
      if Scheme_End = 0 then
         return "";
      end if;

      declare
         Host_Start : constant Positive := Scheme_End + 3;
         Host_End   : Natural := Resource'Last;
      begin
         if Host_Start > Resource'Last then
            return "";
         end if;

         for Index in Host_Start .. Resource'Last loop
            if Resource (Index) = '/' then
               Host_End := Index - 1;
               exit;
            end if;
         end loop;

         if Host_End < Host_Start then
            return "";
         end if;

         return Resource (Host_Start .. Host_End);
      end;
   end Resource_URL_Host;

end Stabbypossum_URL_Helpers;
