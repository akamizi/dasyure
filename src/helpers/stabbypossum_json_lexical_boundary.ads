package Stabbypossum_JSON_Lexical_Boundary is
   type Scan_Profile is
     (ActivityPub_Document, Spool_Control, Timeline_Page);

   type Scan_Status is
     (Scan_OK,
      Input_Too_Large,
      Invalid_UTF8,
      Invalid_JSON,
      Invalid_Root,
      Duplicate_Key,
      Depth_Limit_Exceeded,
      Node_Limit_Exceeded,
      Member_Limit_Exceeded,
      Array_Limit_Exceeded,
      Member_Name_Limit_Exceeded,
      String_Limit_Exceeded,
      Scan_Internal_Error);

   type Scan_Report is record
      Status        : Scan_Status := Invalid_JSON;
      Input_Bytes   : Natural := 0;
      Node_Count    : Natural := 0;
      Maximum_Depth : Natural := 0;
   end record;

   --  Validates the exact bytes before the JSON backend may construct
   --  a tree. Spool controls and timeline pages are compact and permit only
   --  one final LF; ActivityPub documents retain ordinary RFC 8259
   --  whitespace. Timeline pages use their own larger hard byte ceiling.
   function Scan_Object
     (Input   : String;
      Profile : Scan_Profile) return Scan_Report;
end Stabbypossum_JSON_Lexical_Boundary;
