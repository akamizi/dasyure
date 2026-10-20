package Stabbypossum_Mental_Health_Helpers
  with SPARK_Mode
is
   pragma Pure;

   Synthetic_Contact_Count_Minimum : constant Positive := 512;
   Synthetic_Contact_Count_Maximum : constant Positive := 4_096;
   Synthetic_Contact_Count_Span    : constant Positive :=
     Synthetic_Contact_Count_Maximum - Synthetic_Contact_Count_Minimum + 1;

   Synthetic_Instance_User_Count_Minimum : constant Positive := 1_492;
   Synthetic_Instance_User_Count_Maximum : constant Positive := 2_048;
   Synthetic_Instance_User_Count_Span    : constant Positive :=
     Synthetic_Instance_User_Count_Maximum
       - Synthetic_Instance_User_Count_Minimum + 1;
   subtype Synthetic_Instance_User_Count is Natural range
     Synthetic_Instance_User_Count_Minimum ..
     Synthetic_Instance_User_Count_Maximum;

   Synthetic_Active_Month_Permille_Minimum : constant Positive := 650;
   Synthetic_Active_Month_Permille_Maximum : constant Positive := 800;
   Synthetic_Active_Halfyear_Permille_Minimum : constant Positive := 850;
   Synthetic_Active_Halfyear_Permille_Maximum : constant Positive := 950;

   Synthetic_NodeInfo_Starting_Post_Minimum : constant Positive := 256;
   Synthetic_NodeInfo_Starting_Post_Maximum : constant Positive := 512;
   Synthetic_NodeInfo_Starting_Post_Span    : constant Positive :=
     Synthetic_NodeInfo_Starting_Post_Maximum
       - Synthetic_NodeInfo_Starting_Post_Minimum + 1;
   Synthetic_NodeInfo_Daily_Growth_Percent : constant Positive := 3;
   Synthetic_NodeInfo_Max_Day              : constant Positive := 1_000_000;

   subtype Synthetic_NodeInfo_Day_Number is
     Natural range 0 .. Synthetic_NodeInfo_Max_Day;
   subtype Synthetic_NodeInfo_Starting_Post_Count is Natural range
     Synthetic_NodeInfo_Starting_Post_Minimum ..
     Synthetic_NodeInfo_Starting_Post_Maximum;

   First_World_War_Day_Count : constant Positive := 1_568;

   function Is_Authenticated (Viewer_UID : String) return Boolean
   with
     Global => null,
     Post => Is_Authenticated'Result = (Viewer_UID'Length > 0);

   function May_Enumerate_Contacts
     (Viewer_UID  : String;
      Account_UID : String) return Boolean
   with
     Global => null,
     Post =>
       May_Enumerate_Contacts'Result =
         (Viewer_UID'Length > 0
          and then Account_UID'Length > 0
          and then Viewer_UID = Account_UID);

   function Visible_Contact_Count
     (Authenticated : Boolean;
      Real_Count    : Natural;
      Entropy       : Natural) return Natural
   with
     Global => null,
     Post =>
       (if Authenticated
        then Visible_Contact_Count'Result = Real_Count
        else Visible_Contact_Count'Result in
          Synthetic_Contact_Count_Minimum ..
          Synthetic_Contact_Count_Maximum);

   function Post_Count_Baseline
     (Followers_Count : Natural;
      Following_Count : Natural) return Natural
   with
     Global => null,
     Post => Post_Count_Baseline'Result <= Natural'Last / 2;

   function Visible_Post_Count
     (Authenticated   : Boolean;
      Real_Count      : Natural;
      Followers_Count : Natural;
      Following_Count : Natural;
      Entropy          : Natural) return Natural
   with
     Global => null,
     Post =>
       (if Authenticated
        then Visible_Post_Count'Result = Real_Count
        else Visible_Post_Count'Result >=
          Post_Count_Baseline (Followers_Count, Following_Count)
          and then Visible_Post_Count'Result <=
            2 * Post_Count_Baseline (Followers_Count, Following_Count));

   function Synthetic_Join_Day_Offset
     (Entropy : Natural) return Natural
   with
     Global => null,
     Post => Synthetic_Join_Day_Offset'Result < First_World_War_Day_Count;

   function Visible_Instance_User_Count
     (Authenticated : Boolean;
      Real_Count    : Natural;
      Entropy       : Natural) return Natural
   with
     Global => null,
     Post =>
       (if Authenticated
        then Visible_Instance_User_Count'Result = Real_Count
        else Visible_Instance_User_Count'Result in
          Synthetic_Instance_User_Count_Minimum ..
          Synthetic_Instance_User_Count_Maximum);

   function Synthetic_Active_Month_Count
     (Users_Total : Synthetic_Instance_User_Count;
      Entropy     : Natural) return Natural
   with
     Global => null,
     Post =>
       Synthetic_Active_Month_Count'Result >=
         Users_Total * Synthetic_Active_Month_Permille_Minimum / 1_000
       and then Synthetic_Active_Month_Count'Result <=
         Users_Total * Synthetic_Active_Month_Permille_Maximum / 1_000;

   function Synthetic_Active_Halfyear_Count
     (Users_Total : Synthetic_Instance_User_Count;
      Entropy     : Natural) return Natural
   with
     Global => null,
     Post =>
       Synthetic_Active_Halfyear_Count'Result >=
         Users_Total * Synthetic_Active_Halfyear_Permille_Minimum / 1_000
       and then Synthetic_Active_Halfyear_Count'Result <=
         Users_Total * Synthetic_Active_Halfyear_Permille_Maximum / 1_000;

   function NodeInfo_Schedule_Offset
     (Instance_Key : String) return Natural
   with
     Global => null,
     Post =>
       NodeInfo_Schedule_Offset'Result <
         Synthetic_NodeInfo_Starting_Post_Span;

   function Synthetic_NodeInfo_Starting_Posts
     (Schedule_Offset : Natural)
      return Synthetic_NodeInfo_Starting_Post_Count
   with
     Global => null,
     Post => Synthetic_NodeInfo_Starting_Posts'Result in
       Synthetic_NodeInfo_Starting_Post_Minimum ..
       Synthetic_NodeInfo_Starting_Post_Maximum;

   function Synthetic_NodeInfo_Daily_Increment
     (Starting_Posts : Synthetic_NodeInfo_Starting_Post_Count) return Positive
   with
     Global => null,
     Post =>
       Synthetic_NodeInfo_Daily_Increment'Result =
         (Starting_Posts * Synthetic_NodeInfo_Daily_Growth_Percent + 99)
           / 100;

   function Synthetic_NodeInfo_Post_Total
     (Day_Number      : Synthetic_NodeInfo_Day_Number;
      Starting_Posts  : Synthetic_NodeInfo_Starting_Post_Count) return Natural
   with
     Global => null,
     Post =>
       Synthetic_NodeInfo_Post_Total'Result >=
         Starting_Posts;
end Stabbypossum_Mental_Health_Helpers;
