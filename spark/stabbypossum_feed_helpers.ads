package Stabbypossum_Feed_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Max_Subscriptions       : constant Positive := 8;
   Max_Snapshot_Entries    : constant Positive := 256;
   Fallback_Word_Limit     : constant Positive := 30;
   Max_Title_Bytes         : constant Positive := 1_024;
   Max_Subtitle_Bytes      : constant Positive := 65_536;
   Max_Entry_Content_Bytes : constant Positive := 65_536;

   type Feed_Kind is
     (Unsupported_Feed, RSS_2_0_Feed, Atom_Feed, WordPress_JSON_Feed);
   type Subtitle_Source is
     (No_Subtitle, Complete_Summary, Content_Preview);

   function Can_Subscribe (Current_Count : Natural) return Boolean
   with
     Global => null,
     Post =>
       Can_Subscribe'Result = (Current_Count < Max_Subscriptions);

   function Select_Subtitle
     (Has_Summary : Boolean;
      Has_Content : Boolean) return Subtitle_Source
   with
     Global => null,
     Post =>
       (if Has_Summary
        then Select_Subtitle'Result = Complete_Summary
        elsif Has_Content
        then Select_Subtitle'Result = Content_Preview
        else Select_Subtitle'Result = No_Subtitle);

   function Is_Importable
     (Has_Title   : Boolean;
      Has_URL     : Boolean;
      Has_Summary : Boolean;
      Has_Content : Boolean) return Boolean
   with
     Global => null,
     Post =>
       Is_Importable'Result =
         (Has_Title
          and then Has_URL
          and then (Has_Summary or else Has_Content));

   --  Returns the number of leading bytes containing at most Word_Limit
   --  whitespace-delimited words. UTF-8 bytes above ASCII are never treated
   --  as separators, so the returned boundary cannot cut a multibyte code
   --  point in otherwise valid UTF-8 text.
   function Word_Preview_Length
     (Source     : String;
      Word_Limit : Positive := Fallback_Word_Limit) return Natural
   with
     Global => null,
     Post => Word_Preview_Length'Result <= Source'Length;

   function Imported_Content_Warning (NSFW : Boolean) return String
   with
     Global => null,
     Post =>
       (if NSFW
        then Imported_Content_Warning'Result = "NSFW"
        else Imported_Content_Warning'Result = "");
end Stabbypossum_Feed_Helpers;
