package Stabbypossum_Follow_Maturity_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Required_Authored_Posts : constant Positive := 3;
   Max_Outbox_Pages        : constant Positive := 32;
   Max_Activities_Checked  : constant Positive := 512;
   Max_Linked_Fetches      : constant Positive := 64;

   subtype Authored_Post_Count is
     Natural range 0 .. Required_Authored_Posts;

   type Fetch_Disposition is
     (Fetch_OK, Fetch_Final_Failure, Fetch_Transient_Failure);

   type Maturity_Decision is
     (Eligible, Insufficient, Retry);

   function Gate_Enabled (Disabled_By_User : Boolean) return Boolean
   with
     Global => null,
     Post => Gate_Enabled'Result = not Disabled_By_User;

   function Classify_Status (Status : Integer) return Fetch_Disposition
   with
     Global => null,
     Post =>
       Classify_Status'Result =
         (if Status in 200 .. 299
          then Fetch_OK
          elsif Status = 0
            or else Status = 408
            or else Status = 425
            or else Status = 429
            or else Status in 500 .. 599
          then Fetch_Transient_Failure
          else Fetch_Final_Failure);

   function Is_Authored_Content_Create
     (Expected_Actor : String;
      Activity_Type  : String;
      Activity_Actor : String;
      Object_Type    : String;
      Object_ID      : String;
      Attributed_To  : String) return Boolean
   with
     Global => null,
     Post =>
       Is_Authored_Content_Create'Result =
         (Expected_Actor /= ""
          and then Activity_Type = "Create"
          and then Activity_Actor = Expected_Actor
          and then Object_ID /= ""
          and then Attributed_To = Expected_Actor
          and then
            (Object_Type = "Note"
             or else Object_Type = "Article"
             or else Object_Type = "Page"
             or else Object_Type = "Question"));

   function Add_Qualifying_Post
     (Current : Authored_Post_Count) return Authored_Post_Count
   with
     Global => null,
     Post =>
       Add_Qualifying_Post'Result =
         (if Current = Required_Authored_Posts
          then Current
          else Current + 1);

   function Decide
     (Count                 : Authored_Post_Count;
      Had_Transient_Failure : Boolean) return Maturity_Decision
   with
     Global => null,
     Post =>
       Decide'Result =
         (if Count = Required_Authored_Posts
          then Eligible
          elsif Had_Transient_Failure
          then Retry
          else Insufficient);
end Stabbypossum_Follow_Maturity_Helpers;
